import AppKit
import ForcequitterKit
import ModuleKit
import Observation
import RadarCore

/// State and behaviour behind Radar: who else is on this network.
@MainActor
@Observable
public final class RadarModel {
    /// How much a row tells.
    enum Depth: String, CaseIterable {
        /// What it is and what it is called.
        case simple
        /// Addresses and maker as well.
        case pro
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        var scan: @Sendable () async -> Look = { await background { Radar.scan() } }
        var now: @Sendable () -> Date = { Date() }
        var copy: @MainActor @Sendable (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        var openSettings: @MainActor @Sendable () -> Void = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") { NSWorkspace.shared.open(url) }
        }
    }

    /// What the last look came back with; nil before the first one.
    private(set) var look: Look?
    private(set) var isLooking = false
    var depth = Depth.simple
    var search = ""
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored private let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<Acquaintances>
    @ObservationIgnored private var known = Acquaintances()
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var lookedAt = Date.distantPast
    @ObservationIgnored private var noticeEnd: Hold?
    /// A look is good for this long before opening the module takes another one.
    private static let freshness: TimeInterval = 300

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World(), isLive: true)
    }

    /// - Parameter seen: Hardware addresses that count as seen before, for previews and tests.
    init(context: ModuleContext, world: World, isLive: Bool, seen: [String] = []) {
        self.context = context
        self.world = world
        self.isLive = isLive
        store = Store(file: context.directory.appending(path: "radar.json"))
        if isLive { known = store.load() ?? Acquaintances() }
        seen.forEach { known.firstSeen[$0] = .distantPast }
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
        if world.now().timeIntervalSince(lookedAt) > Self.freshness { scan() }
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
