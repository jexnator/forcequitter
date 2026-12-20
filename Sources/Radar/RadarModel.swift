import AppKit
import ForcequitterKit
import ModuleKit
import Observation
import RadarCore
import TelemetryCore

/// State and behaviour behind Radar: who else is on this network.
@MainActor
@Observable
public final class RadarModel {
    /// What the module shows.
    enum Area: String, CaseIterable {
        /// The devices: what each is and what it is called.
        case devices
        /// The devices with addresses and makers as well.
        case details
        /// How fast the connection to the internet is.
        case speed

        var title: String {
            switch self {
            case .devices: "Devices"
            case .details: "Details"
            case .speed: "Speed"
            }
        }
    }

    /// Where a measurement of the connection stands.
    enum Phase: Equatable {
        case idle
        /// Running, with what is going through the line right now in bits per second.
        case measuring(down: Double, up: Double)
        case failed
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        var scan: @Sendable () async -> Look = {
            await background {
                var world = Radar.World()
                world.helper = { (try? RootAccess.send(RadarCall.neighbors).get())?.neighbors ?? [] }
                return Radar.scan(world)
            }
        }
        var now: @Sendable () -> Date = { Date() }
        var copy: @MainActor @Sendable (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        var openSettings: @MainActor @Sendable () -> Void = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") { NSWorkspace.shared.open(url) }
        }
        /// Starts a measurement of the connection. Returns how to wait for it and how to call it off.
        var measure: @Sendable () -> (result: @Sendable () async -> SpeedResult?, cancel: @Sendable () -> Void) = {
            let run = SpeedTest.Run()
            return ({ await run.result() }, { run.cancel() })
        }
        /// Bytes since boot through the real network interfaces.
        var traffic: @Sendable () -> (received: UInt64, sent: UInt64) = { NetworkMeter.totals() }
        var canMeasure = SpeedTest.isAvailable
    }

    /// What the last look came back with; nil before the first one.
    private(set) var look: Look?
    private(set) var isLooking = false
    var area = Area.devices
    var search = ""
    private(set) var phase = Phase.idle
    /// The last measurement, and the ones before it.
    private(set) var speed: SpeedResult?
    private(set) var history = SpeedHistory()
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored private let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<Acquaintances>
    @ObservationIgnored private var known = Acquaintances()
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var lookedAt = Date.distantPast
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private let speeds: Store<SpeedHistory>
    @ObservationIgnored private var cancelMeasuring: (@Sendable () -> Void)?
    @ObservationIgnored private var follow: Hold?
    @ObservationIgnored private var counted: (received: UInt64, sent: UInt64, at: TimeInterval)?
    /// A look is good for this long before opening the module takes another one.
    private static let freshness: TimeInterval = 300

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World(), isLive: true)
    }

    /// - Parameters:
    ///   - seen: Hardware addresses that count as seen before, for previews and tests.
    ///   - speeds: Measurements that count as taken before, likewise.
    init(context: ModuleContext, world: World, isLive: Bool, seen: [String] = [], speeds earlier: [SpeedResult] = []) {
        self.context = context
        self.world = world
        self.isLive = isLive
        store = Store(file: context.directory.appending(path: "radar.json"))
        speeds = Store(file: context.directory.appending(path: "speed.json"))
        if isLive {
            known = store.load() ?? Acquaintances()
            history = speeds.load() ?? SpeedHistory()
            speed = history.results.last
        }
        seen.forEach { known.firstSeen[$0] = .distantPast }
        earlier.forEach { history.add($0) }
        if !earlier.isEmpty { speed = earlier.last }
    }

    // MARK: Lifecycle

    public func start() {}

    /// Looks when the module comes on screen, unless it has looked a moment ago. Nothing runs
    /// while it is out of sight: the network is only ever asked when the user is here to see it.
    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            noticeEnd?.release()
            return notice = nil
        }
        if area != .speed, world.now().timeIntervalSince(lookedAt) > Self.freshness { scan() }
    }

    public func stop() {
        cancelMeasuring?()
    }

    // MARK: Speed

    var isMeasuring: Bool {
        if case .measuring = phase { true } else { false }
    }

    var canMeasure: Bool { world.canMeasure }

    /// What the connection usually delivers, in bits per second, from the earlier measurements.
    var usual: Double? {
        speed.flatMap { history.usual(before: $0) }
    }

    /// Measures the connection: down first, then up. While it runs, what goes through the line is
    /// read four times a second, which is what moves the dial; that clock only lasts as long.
    func measure() {
        guard world.canMeasure, !isMeasuring else { return }
        phase = .measuring(down: 0, up: 0)
        counted = nil
        let run = world.measure()
        cancelMeasuring = run.cancel
        follow = context.sample(every: 0.25, "Follows the measurement of the connection") { [weak self] in self?.count() }
        Task { [weak self] in
            let result = await run.result()
            self?.finish(result)
        }
    }

    func cancelMeasure() {
        cancelMeasuring?()
    }

    private func count() {
        let totals = world.traffic(), now = ProcessInfo.processInfo.systemUptime
        defer { counted = (totals.received, totals.sent, now) }
        guard let counted, now > counted.at, totals.received >= counted.received, totals.sent >= counted.sent, isMeasuring else { return }
        let seconds = now - counted.at
        phase = .measuring(down: Double(totals.received - counted.received) * 8 / seconds, up: Double(totals.sent - counted.sent) * 8 / seconds)
    }

    private func finish(_ result: SpeedResult?) {
        follow?.release()
        follow = nil
        cancelMeasuring = nil
        guard let result else { return phase = .failed }
        phase = .idle
        speed = result
        history.add(result)
        if isLive { try? speeds.save(history) }
        context.host.acknowledge()
    }

    // MARK: Looking

    var devices: [Device] {
        guard case .devices(let devices) = look else { return [] }
        let needle = search.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return devices }
        return devices.filter { device in
            [device.title, device.kind.title, device.ip, device.mac, device.vendor ?? "", device.announcement ?? ""]
                .contains { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    var total: Int {
        if case .devices(let devices) = look { devices.count } else { 0 }
    }

    func scan() {
        guard !isLooking else { return }
        isLooking = true
        lookedAt = world.now()
        Task { [weak self, world] in
            let look = await world.scan()
            self?.take(look)
        }
    }

    private func take(_ look: Look) {
        isLooking = false
        guard case .devices(let devices) = look else { return self.look = look }
        self.look = .devices(known.meet(devices, at: world.now()))
        if isLive { try? store.save(known) }
    }

    func copy(_ text: String, as what: String) {
        world.copy(text)
        notice = Headline(title: "\(what) copied.", detail: text)
        noticeEnd?.release()
        noticeEnd = context.after(4) { [weak self] in self?.notice = nil }
    }

    func openSettings() {
        world.openSettings()
    }
}
