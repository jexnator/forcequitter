import AppKit
import BatteryCore
import ForcequitterKit
import Hardware
import ModuleKit
import Observation

/// What the module remembers between launches: the level a discharge runs down to.
struct BatterySettings: Codable, Equatable, Sendable {
    var target = 60
}

/// State and behaviour behind the battery.
@MainActor
@Observable
public final class BatteryModel {
    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        var read: @Sendable () async -> BatteryReading?
        /// The charge limit and the battery's health, which take a moment to find out.
        var facts: @Sendable () async -> BatteryFacts = { await background { Battery.facts() } }
        /// Whether this Mac has the switch that lets it ignore its power adapter.
        var canDrain = false
        var connect: @Sendable (_ onLoss: @escaping @Sendable () -> Void) -> HelperLine<BatteryCall>? = { HelperLine.open(onLoss: $0) }
        var ask: @Sendable (BatteryCall) async -> DrainReport? = { await HelperLine.ask($0) }
        var openSettings: @MainActor () -> Void = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") { NSWorkspace.shared.open(url) }
        }

        /// The world as it is.
        static func real() -> World {
            let sensors = Lazy { SystemSensors() }
            let thermometer = Lazy { sensors.value.map(Thermometer.init) }
            return World(read: {
                await background {
                    var reading = Battery.reading()
                    reading?.temperature = thermometer.value?.temperatures().battery
                    return reading
                }
            }, canDrain: sensors.value.map(Drain.isOffered) ?? false)
        }
    }

    private(set) var reading: BatteryReading?
    private(set) var facts = BatteryFacts()
    /// The level a discharge runs down to, in percent.
    private(set) var target = 60
    private(set) var isDraining = false
    private(set) var isBusy = false
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<BatterySettings>
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var line: HelperLine<BatteryCall>?
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private var generation = 0

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: .real(), isLive: true)
    }

    init(context: ModuleContext, world: World, isLive: Bool) {
        self.context = context
        self.world = world
        self.isLive = isLive
        store = Store(file: context.directory.appending(path: "battery.json"))
        if isLive, let settings = store.load(), Drain.levels.contains(settings.target) { target = settings.target }
    }

    // MARK: Lifecycle

    public func start() {
        context.sample(every: 10, "Reads the battery every 10 s") { [weak self] in self?.look() }
    }

    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            noticeEnd?.release()
            return notice = nil
        }
        look()
        Task { [weak self, world] in
            let facts = await world.facts()
            self?.facts = facts
        }
    }

    /// Hangs up, which is all it takes: the helper switches the adapter back on when the line ends.
    public func stop() {
        generation += 1
        line?.close()
        line = nil
        isDraining = false
    }

    // MARK: Discharge

    /// The slider's position between 0 and 1, in steps of five percent.
    var targetShare: Double {
        get { Double(target - Drain.levels.lowerBound) / Double(Drain.levels.upperBound - Drain.levels.lowerBound) }
        set {
            let span = Double(Drain.levels.upperBound - Drain.levels.lowerBound)
            target = Drain.levels.lowerBound + Int((min(max(newValue, 0), 1) * span / 5).rounded()) * 5
        }
    }

    /// The knob was let go.
    func setTarget() {
        if isLive { try? store.save(BatterySettings(target: target)) }
        if isDraining { drain() }
    }

    func drain() {
        guard world.canDrain, !isBusy else { return }
        guard context.host.root == .on else {
            return show(Headline(title: "That needs root access.", detail: "The power adapter belongs to the Mac. Unlock root access at the top right.", isAlert: true))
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
        let target = target
        Task {
            let report = await line.send(.drain(to: target))
            isBusy = false
            if report?.state == .draining {
                isDraining = true
            } else {
                stop()
                show(Self.explanation(for: report))
            }
            look()
        }
    }

    /// The line went down during a discharge: the helper ended it, or is gone. Either way the
    /// adapter is back on. What is left to do is to find out why and say so.
    private func lost(_ generation: Int) {
        guard generation == self.generation, line != nil else { return }
        line = nil
        isDraining = false
        Task {
            show(Self.explanation(for: await world.ask(.report), wasRunning: true))
            look()
        }
    }

    static func explanation(for report: DrainReport?, wasRunning: Bool = false) -> Headline {
        switch report?.state {
        case .done:
            Headline(title: wasRunning ? "Down to \(report?.target ?? 0) %." : "Already at \(report?.target ?? 0) % or below.",
                     detail: wasRunning ? "The power adapter is back on." : "There is nothing to use up.", isAlert: !wasRunning)
        case .warm:
            Headline(title: "The battery is warm.", detail: "Above 45° the adapter stays on, to go easy on it.", isAlert: true)
        case .refused:
            Headline(title: "This Mac holds on to its adapter.", detail: "It did not switch over. Nothing was changed.", isAlert: true)
        case .idle where wasRunning, nil where wasRunning:
            Headline(title: "The power adapter is back on.", detail: "The helper stopped, and what it held went back.", isAlert: true)
        default:
            Headline(title: "The helper did not answer.", detail: "Turn root access off and on again.", isAlert: true)
        }
    }

    // MARK: Internals

    private func look() {
        Task { [weak self, world] in
            let reading = await world.read()
            self?.reading = reading
        }
    }

    func openSettings() {
        world.openSettings()
    }

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeEnd?.release()
        noticeEnd = context.after(8) { [weak self] in self?.notice = nil }
    }
}
