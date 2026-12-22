import FansCore
import ForcequitterKit
import Foundation
import Hardware
import ModuleKit
import Observation

/// What the user can ask of the fans.
enum FanPreset: String, CaseIterable, Sendable {
    /// macOS runs the fans, as it does on a Mac without Forcequitter.
    case system
    /// As slow as they turn, for as long as the heat allows it.
    case quiet
    /// Starts earlier than macOS and keeps the Mac cooler.
    case cool
    /// Everything the fans have.
    case full
    /// The user's own curve.
    case own

    var title: String {
        switch self {
        case .system: "macOS"
        case .quiet: "Quiet"
        case .cool: "Cool"
        case .full: "Full"
        case .own: "Own"
        }
    }
}

/// The user's own curve: a steady speed up to one temperature, full speed from another one on, and
/// a straight line between the two. Remembered between launches. Which preset is on is not, on
/// purpose: a restart always begins with macOS in control.
struct FanCurve: Codable, Equatable, Sendable {
    /// The steady speed, as a share of what the fans can do.
    var level = 0.2
    /// Up to here it stays at that.
    private(set) var start = 60.0
    /// From here on it is full speed.
    private(set) var full = 90.0

    /// As far as the two temperatures can go. They keep a distance, and the guard is not outdone.
    static let heats = 35.0...FanControl.limit
    private static let distance = 5.0

    init(level: Double = 0.2, start: Double = 60, full: Double = 90) {
        self.level = min(max(level, 0), 1)
        self.full = min(max(full, Self.heats.lowerBound + Self.distance), Self.heats.upperBound)
        self.start = min(max(start, Self.heats.lowerBound), self.full - Self.distance)
    }

    /// Whatever the file says, what comes out is a curve that can be used. A file from before there
    /// were curves knows one fixed speed; if that was full speed, it has a preset of its own now.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self), usual = FanCurve()
        let level = try values.decodeIfPresent(Double.self, forKey: .level) ?? usual.level
        self.init(level: values.contains(.start) || level < 1 ? level : usual.level,
                  start: try values.decodeIfPresent(Double.self, forKey: .start) ?? usual.start,
                  full: try values.decodeIfPresent(Double.self, forKey: .full) ?? usual.full)
    }

    /// Moves the first temperature. The second one makes room for it.
    mutating func setStart(_ heat: Double) {
        start = min(max(heat.rounded(), Self.heats.lowerBound), Self.heats.upperBound - Self.distance)
        full = max(full, start + Self.distance)
    }

    /// Moves the second temperature. The first one makes room for it.
    mutating func setFull(_ heat: Double) {
        full = min(max(heat.rounded(), Self.heats.lowerBound + Self.distance), Self.heats.upperBound)
        start = min(start, full - Self.distance)
    }

    /// Moves the steady speed, in steps of five percent.
    mutating func setLevel(_ share: Double) {
        level = (min(max(share, 0), 1) * 20).rounded() / 20
    }

    var plan: FanPlan { .curve([.init(heat: start, share: level), .init(heat: full, share: 1)]) }
}

/// State and behaviour behind the fans.
@MainActor
@Observable
public final class FansModel {
    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        /// Speeds and the hottest sensor. Reading needs no root.
        var read: @Sendable () async -> (fans: [Fan], heat: Double?)
        /// Opens a line; the helper holds the fans for as long as it is up.
        var connect: @Sendable (_ onLoss: @escaping @Sendable () -> Void) -> HelperLine<FansCall>? = { HelperLine.open(onLoss: $0) }
        /// One question to the helper without a line of its own.
        var ask: @Sendable (FansCall) async -> FanReport? = { await HelperLine.ask($0) }

        /// The world as it is.
        static func real() -> World {
            let thermometer = Lazy { SystemSensors().map(Thermometer.init) }
            return World(read: {
                await background {
                    guard let thermometer = thermometer.value else { return ([], nil) }
                    let heat = thermometer.temperatures()
                    return (thermometer.fans(), [heat.processor, heat.graphics].compactMap { $0 }.max())
                }
            })
        }
    }

    /// Who has the fans while this module leaves them alone.
    enum Holder: Sendable {
        /// Another part of Forcequitter, over a line of its own: a boost.
        case boost
        /// A program that is none of ours.
        case stranger
    }

    private(set) var preset = FanPreset.system
    private(set) var curve = FanCurve()
    private(set) var fans: [Fan] = []
    private(set) var heat: Double?
    /// What the helper asks of each fan right now, and whether the heat asks for more than the preset.
    private(set) var report: FanReport?
    private(set) var holder: Holder?
    private(set) var isBusy = false
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored private let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<FanCurve>
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var line: HelperLine<FansCall>?
    @ObservationIgnored private var noticeEnd: Hold?
    /// Tells apart the line that is open now from one that was closed before its loss was reported.
    @ObservationIgnored private var generation = 0

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: .real(), isLive: true)
    }

    init(context: ModuleContext, world: World, isLive: Bool) {
        self.context = context
        self.world = world
        self.isLive = isLive
        store = Store(file: context.directory.appending(path: "fans.json"))
        if isLive { curve = store.load() ?? FanCurve() }
    }

    // MARK: Lifecycle

    public func start() {
        context.sample(every: 2, "Reads fan speeds every 2 s") { [weak self] in self?.look() }
    }

    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            noticeEnd?.release()
            return notice = nil
        }
        look()
    }

    /// Hangs up, which is all it takes: the helper gives the fans back when the line ends.
    public func stop() {
        generation += 1
        line?.close()
        line = nil
        preset = .system
        report = nil
    }

    // MARK: Presets

    func plan(for preset: FanPreset) -> FanPlan? {
        switch preset {
        case .system: nil
        case .quiet: .level(0)
        case .cool: .cool
        case .full: .level(1)
        case .own: curve.plan
        }
    }

    func choose(_ wanted: FanPreset) {
        guard !isBusy else { return }
        guard let plan = plan(for: wanted) else {
            stop()
            return look()
        }
        guard context.host.root == .on else {
            return show(Headline(title: "Fans need root access.", detail: "Reading works for anyone, setting a speed does not.", isAlert: true,
                                 offer: context.host.unlock { [weak self] in self?.choose(wanted) }))
        }
        if line == nil {
            generation += 1
            let generation = generation
            line = world.connect { [weak self] in Task { @MainActor in self?.lost(generation) } }
        }
        guard let line else {
            return show(Headline(title: "The helper is out of reach.", detail: "Turn root access off and on again.", isAlert: true))
        }
        isBusy = true
        let generation = generation
        Task {
            let report = await line.send(.hold(plan))
            isBusy = false
            // Let go while the answer was on its way: the line is gone, and macOS has the fans.
            guard generation == self.generation else { return }
            if let report, report.state == .held {
                preset = wanted
                self.report = report
            } else {
                stop()
                show(Self.explanation(for: report))
            }
            look()
        }
    }

    /// Changes the own curve; the fans follow once the hand lets go.
    func shape(_ change: (inout FanCurve) -> Void) {
        change(&curve)
    }

    /// The hand let go of the curve.
    func keepShape() {
        if isLive { try? store.save(curve) }
        if preset == .own { choose(.own) }
    }

    /// The line went down while fans were held: the helper took them back, or it is gone. Either
    /// way macOS has the fans. What is left to do is to find out why and say so.
    private func lost(_ generation: Int) {
        guard generation == self.generation, line != nil else { return }
        stop()
        Task {
            let report = await world.ask(.report)
            show([.noSensors, .stuck, .refused].contains(report?.state)
                 ? Self.explanation(for: report)
                 : Headline(title: "macOS has the fans again.", detail: "The helper stopped, and what it held went back.", isAlert: true))
            look()
        }
    }

    static func explanation(for report: FanReport?) -> Headline {
        switch report?.state {
        case .noSensors:
            Headline(title: "No temperature to watch.", detail: "Without one the fans cannot be guarded, so they stay with macOS.", isAlert: true)
        case .stuck:
            Headline(title: "A fan does not follow.", detail: (report?.detail ?? "It turns far too slowly.") + " macOS has them again.", isAlert: true)
        case .refused:
            Headline(title: "This Mac keeps its fans to itself.",
                     detail: report?.detail.map { "macOS stays in control. Refused at \($0)." } ?? "It did not take the speed. macOS stays in control.", isAlert: true)
        default:
            Headline(title: "The helper did not answer.", detail: "Turn root access off and on again.", isAlert: true)
        }
    }

    // MARK: Internals

    private func look() {
        let line = line, isRooted = context.host.root == .on
        // The model may be gone by the time the controller has answered.
        Task { [weak self, world] in
            let reading = await world.read(), isHeld = reading.fans.contains(where: \.isHeld)
            // The helper is only asked where there is something to learn from it.
            let report = line != nil ? await line?.send(.report) : isHeld && isRooted ? await world.ask(.report) : nil
            guard let self else { return }
            fans = reading.fans
            heat = reading.heat
            if preset != .system {
                if let report, report.state == .held { self.report = report }
                holder = nil
            } else if line == nil {
                holder = !isHeld ? nil : report?.state == .held ? .boost : .stranger
            }
        }
    }

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeEnd?.release()
        noticeEnd = context.after(8) { [weak self] in self?.notice = nil }
    }
}
