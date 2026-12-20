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
    /// Starts earlier than macOS and keeps the Mac cooler.
    case cool
    /// Everything the fans have.
    case full
    /// A fixed speed of the user's choosing.
    case custom

    var title: String {
        switch self {
        case .system: "macOS"
        case .cool: "Cool"
        case .full: "Full"
        case .custom: "Custom"
        }
    }

    /// The curve of "Cool": moving air well before macOS would, and everything from 90 °C on.
    static let coolCurve = FanPlan.curve([.init(heat: 50, share: 0.15), .init(heat: 65, share: 0.4), .init(heat: 80, share: 0.75), .init(heat: 90, share: 1)])
}

/// What the module remembers between launches: the speed of "Custom". Which preset is on is not
/// remembered on purpose, so that a restart always begins with macOS in control.
struct FanSettings: Codable, Equatable, Sendable {
    var level = 0.5
}

/// State and behaviour behind the fans.
@MainActor
@Observable
public final class FansModel {
    /// An open line to the helper. The helper holds the fans for as long as it is up.
    struct Line: Sendable {
        var send: @Sendable (FansCall) async -> FanReport?
        var close: @Sendable () -> Void
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        /// Speeds and the hottest sensor. Reading needs no root.
        var read: @Sendable () async -> (fans: [Fan], heat: Double?)
        /// Opens a line. `onLoss` is called if it goes down without being closed.
        var connect: @Sendable (_ onLoss: @escaping @Sendable () -> Void) -> Line?
        /// One question to the helper without a line, for after a line went down.
        var ask: @Sendable (FansCall) async -> FanReport?

        /// The world as it is.
        static func real() -> World {
            let thermometer = Lazy { SystemSensors().map(Thermometer.init) }
            let queue = DispatchQueue(label: "fans", qos: .utility)
            @Sendable func off<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
                await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: work()) } }
            }
            return World(read: {
                await off {
                    guard let thermometer = thermometer.value else { return ([], nil) }
                    let heat = thermometer.temperatures()
                    return (thermometer.fans(), [heat.processor, heat.graphics].compactMap { $0 }.max())
                }
            }, connect: { onLoss in
                guard let session = RootAccess.Session(onLoss: onLoss) else { return nil }
                return Line(send: { call in await off { try? session.send(call).get() } }, close: { session.close() })
            }, ask: { call in
                await off { try? RootAccess.send(call).get() }
            })
        }
    }

    private(set) var preset = FanPreset.system
    /// The speed of "Custom", as a share of each fan's range.
    var level = 0.5
    private(set) var fans: [Fan] = []
    private(set) var heat: Double?
    /// Revolutions asked of each fan while they are held.
    private(set) var targets: [Double] = []
    private(set) var isBusy = false
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored private let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<FanSettings>
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var line: Line?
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
        if isLive, let settings = store.load(), (0...1).contains(settings.level) { level = settings.level }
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
        hangUp()
        preset = .system
        targets = []
    }

    // MARK: Presets

    func plan(for preset: FanPreset) -> FanPlan? {
        switch preset {
        case .system: nil
        case .cool: FanPreset.coolCurve
        case .full: .level(1)
        case .custom: .level(level)
        }
    }

    func choose(_ wanted: FanPreset) {
        guard !isBusy else { return }
        guard let plan = plan(for: wanted) else {
            stop()
            return look()
        }
        guard context.host.root == .on else {
            return show(Headline(title: "Fans need root access.", detail: "Reading works for anyone, setting a speed does not. Unlock root access at the top right.", isAlert: true))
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
        Task {
            let report = await line.send(.hold(plan))
            isBusy = false
            take(report, wanted: wanted)
            look()
        }
    }

    /// The knob of "Custom" was let go.
    func setLevel() {
        if isLive { try? store.save(FanSettings(level: level)) }
        if preset == .custom { choose(.custom) }
    }

    private func take(_ report: FanReport?, wanted: FanPreset) {
        guard let report, report.state == .held else {
            stop()
            return show(Self.explanation(for: report?.state))
        }
        preset = wanted
        targets = report.targets
    }

    /// The line went down while fans were held: the helper took them back, or it is gone. Either
    /// way macOS has the fans. What is left to do is to find out why and say so.
    private func lost(_ generation: Int) {
        guard generation == self.generation, line != nil else { return }
        line = nil
        preset = .system
        targets = []
        Task {
            let report = await world.ask(.report)
            show(report?.state == .tooHot || report?.state == .noSensors || report?.state == .refused
                 ? Self.explanation(for: report?.state)
                 : Headline(title: "macOS has the fans again.", detail: "The helper stopped, and what it held went back.", isAlert: true))
            look()
        }
    }

    static func explanation(for state: FanReport.State?) -> Headline {
        switch state {
        case .tooHot:
            Headline(title: "Too hot. macOS has the fans.", detail: "At \(Int(FanControl.limit))° they always go back to macOS, whatever is set.", isAlert: true)
        case .noSensors:
            Headline(title: "No temperature to watch.", detail: "Without one the fans cannot be guarded, so they stay with macOS.", isAlert: true)
        case .refused:
            Headline(title: "This Mac keeps its fans to itself.", detail: "It did not take the speed. macOS stays in control.", isAlert: true)
        default:
            Headline(title: "The helper did not answer.", detail: "Turn root access off and on again.", isAlert: true)
        }
    }

    // MARK: Internals

    private func hangUp() {
        generation += 1
        line?.close()
        line = nil
    }

    private func look() {
        // The model may be gone by the time the controller has answered.
        Task { [weak self, world] in
            let reading = await world.read()
            self?.fans = reading.fans
            self?.heat = reading.heat
        }
    }

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeEnd?.release()
        noticeEnd = context.after(8) { [weak self] in self?.notice = nil }
    }
}

/// A value that is worked out on first use, from whichever thread comes first.
private final class Lazy<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let make: () -> Value
    private var made: Value?

    init(_ make: @escaping () -> Value) {
        self.make = make
    }

    var value: Value {
        lock.withLock {
            if let made { return made }
            let value = make()
            made = value
            return value
        }
    }
}
