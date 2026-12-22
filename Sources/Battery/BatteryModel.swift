import AppKit
import BatteryCore
import ForcequitterKit
import Hardware
import ModuleKit
import Observation
import ProcessesCore
import ToolsCore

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
        /// Who works hardest. Told whether the root helper may be asked for what belongs to others.
        var hardest: @Sendable (Bool) async -> Worker? = { _ in nil }
        /// Whether this Mac has the switch that lets it ignore its power adapter.
        var canDrain = false
        /// Whether this Mac has Low Power Mode.
        var canSave: @Sendable () async -> Bool = { await background { Energy.probe().hasLow } }
        var isSaving: @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
        var energyProfile: @Sendable () async -> EnergyProfile = { await background { Energy.current() } }
        var setEnergy: @Sendable (EnergyProfile) async -> Bool = { await HelperLine.ask(EnergyCall.set($0)) == true }
        var connect: @Sendable (_ onLoss: @escaping @Sendable () -> Void) -> HelperLine<BatteryCall>? = { HelperLine.open(onLoss: $0) }
        var ask: @Sendable (BatteryCall) async -> DrainReport? = { await HelperLine.ask($0) }
        /// Keeps the Mac awake, and tells when it goes to sleep all the same (true) and when it is
        /// back (false). Returns how to stop.
        var attend: @MainActor @Sendable (@escaping @MainActor (Bool) -> Void) -> @MainActor () -> Void = { Self.attend($0) }
        var now: @Sendable () -> Date = { Date() }
        /// The page with the charge limit, behind the button next to "Charging". macOS has no
        /// name for that place itself.
        var openSettings: @MainActor @Sendable () -> Void = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") { NSWorkspace.shared.open(url) }
        }

        /// The world as it is.
        static func real() -> World {
            let sensors = Lazy { SystemSensors() }, meter = WorkMeter()
            let thermometer = Lazy { sensors.value.map(Thermometer.init) }
            return World(read: {
                await background {
                    var reading = Battery.reading()
                    reading?.temperature = thermometer.value?.temperatures().battery
                    return reading
                }
            }, hardest: { isRooted in
                await meter.hardest { user in
                    (isRooted ? try? RootAccess.send(UsageCall(reader: user)).get() : nil) ?? Usage.overheard(by: user)
                }
            }, canDrain: sensors.value.map(Drain.isOffered) ?? false)
        }

        @MainActor private static func attend(_ onSleep: @escaping @MainActor (Bool) -> Void) -> @MainActor () -> Void {
            let awake = Awake(), center = NSWorkspace.shared.notificationCenter
            awake.hold(display: false)
            let tokens = [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)].map { name, isAsleep in
                center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { onSleep(isAsleep) } }
            }
            return {
                awake.release()
                tokens.forEach(center.removeObserver)
            }
        }
    }

    private(set) var reading: BatteryReading?
    private(set) var facts = BatteryFacts()
    private(set) var hardest: Worker?
    /// The level a discharge runs down to, in percent.
    private(set) var target = 60
    private(set) var isDraining = false
    private(set) var isBusy = false
    private(set) var canSave = false
    /// Low Power Mode is on.
    private(set) var isSaving = false
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<BatterySettings>
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var line: HelperLine<BatteryCall>?
    @ObservationIgnored private var attendance: Hold?
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private var secondLook: Hold?
    /// What Low Power Mode took the place of, for when it is switched off again.
    @ObservationIgnored private var modeBefore = EnergyMode.automatic
    /// macOS takes a moment to report a mode that was just set. Until then the switch is believed.
    @ObservationIgnored private var settling: Hold?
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
        secondLook?.release()
        guard isOnScreen else {
            noticeEnd?.release()
            return notice = nil
        }
        look()
        // Who works hardest shows from the second look on, and nobody waits ten seconds for a name.
        secondLook = context.after(2) { [weak self] in self?.look() }
        Task { [weak self, world] in
            async let facts = world.facts(), canSave = world.canSave()
            let (found, isOffered) = await (facts, canSave)
            self?.facts = found
            self?.canSave = isOffered
        }
    }

    public func stop() {
        isDraining = false
        attendance?.release()
        attendance = nil
        hangUp()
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
            return show(Headline(title: "That needs root access.", detail: "The adapter belongs to the Mac, not to one user.", isAlert: true,
                                 offer: context.host.unlock { [weak self] in self?.drain() }))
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
        let target = target, generation = generation
        Task {
            let report = await line.send(.drain(to: target))
            isBusy = false
            // Stopped while the answer was on its way: the line is gone, and the adapter back on.
            guard generation == self.generation else { return }
            if report?.state == .draining {
                isDraining = true
                attend()
            } else {
                stop()
                show(Self.explanation(for: report))
            }
            look()
        }
    }

    /// With its adapter set aside macOS takes the Mac for unplugged, and would send it to sleep
    /// within minutes. It is kept awake instead, as it would be on the adapter. When it sleeps all
    /// the same because the lid closes, the adapter comes back for as long: nothing runs down
    /// while nobody looks after it.
    private func attend() {
        guard attendance == nil else { return }
        attendance = context.hold("Keeps the Mac awake during a discharge", release: world.attend { [weak self] isAsleep in
            guard let self, isDraining else { return }
            if isAsleep { hangUp() } else { drain() }
        })
    }

    /// Hangs up, which is all it takes: the helper switches the adapter back on when the line ends.
    private func hangUp() {
        generation += 1
        line?.close()
        line = nil
    }

    /// The line went down during a discharge: the helper ended it, or is gone. Either way the
    /// adapter is back on. What is left to do is to find out why and say so.
    private func lost(_ generation: Int) {
        guard generation == self.generation, line != nil else { return }
        stop()
        Task {
            show(Self.explanation(for: await world.ask(.report), wasRunning: true, limit: facts.limit))
            look()
        }
    }

    /// - Parameter limit: The charge limit macOS keeps, up to which it charges again afterwards.
    static func explanation(for report: DrainReport?, wasRunning: Bool = false, limit: Int? = nil) -> Headline {
        switch report?.state {
        case .done:
            Headline(title: wasRunning ? "Down to \(report?.target ?? 0) %." : "Already at \(report?.target ?? 0) % or below.",
                     detail: wasRunning ? "The adapter is back, and macOS charges \(limit.map { "up to \($0) %" } ?? "it") again." : "There is nothing to use up.", isAlert: !wasRunning)
        case .warm:
            Headline(title: "The battery is warm.", detail: "Above \(Int(Drain.warm))° the adapter stays on, to go easy on it.", isAlert: true)
        case .shut:
            Headline(title: "Open the lid first.", detail: "On its battery, a closed Mac goes to sleep.", isAlert: true)
        case .refused:
            Headline(title: "This Mac holds on to its adapter.", detail: "It did not switch over. Nothing was changed.", isAlert: true)
        case .idle where wasRunning, nil where wasRunning:
            Headline(title: "The power adapter is back on.", detail: "The helper stopped, and what it held went back.", isAlert: true)
        default:
            Headline(title: "The helper did not answer.", detail: "Turn root access off and on again.", isAlert: true)
        }
    }

    // MARK: Low Power Mode

    /// Switches it for the power source in use and leaves the other as the user set it in macOS.
    func setSaving(_ isOn: Bool) {
        guard context.host.root == .on else {
            return show(Headline(title: "Low Power Mode needs root access.", detail: "It is a setting of the Mac, not of one user.", isAlert: true,
                                 offer: context.host.unlock { [weak self] in self?.setSaving(isOn) }))
        }
        isSaving = isOn
        settling?.release()
        settling = context.after(3) { [weak self] in
            self?.settling = nil
            self?.look()
        }
        let source: PowerSource = reading?.isOnAdapter == true ? .charger : .battery
        Task {
            if isOn { modeBefore = await world.energyProfile()[source].flatMap { $0 == .low ? nil : $0 } ?? .automatic }
            guard await !world.setEnergy([source: isOn ? .low : modeBefore]) else { return }
            isSaving = !isOn
            show(Headline(title: "Low Power Mode did not change.", detail: "The helper did not answer. Turn root access off and on again.", isAlert: true))
        }
    }

    // MARK: Internals

    /// The way to the program that works hardest, in the list of all programs.
    var way: (@MainActor () -> Void)? {
        hardest.flatMap { context.host.way(to: "processes", "load/" + $0.path.dropFirst()) }
    }

    private func look() {
        if settling == nil, isSaving != world.isSaving() { isSaving.toggle() }
        let isRooted = context.host.root == .on
        Task { [weak self, world] in
            let reading = await world.read()
            if reading != self?.reading { self?.reading = reading }
        }
        Task { [weak self, world] in
            let hardest = await world.hardest(isRooted)
            if hardest != self?.hardest { self?.hardest = hardest }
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
