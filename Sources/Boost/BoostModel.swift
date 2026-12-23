import AppKit
import BoostCore
import FansCore
import ForcequitterKit
import Hardware
import ModuleKit
import Observation
import ProcessesCore
import ToolsCore

/// What happens to an app while another one has the machine.
enum Rule: String, Codable, CaseIterable, Sendable {
    /// Keeps running on the slow cores, last in line for disk and network.
    case slow
    /// Stops completely and keeps its memory. Wakes up the moment it comes to the front.
    case freeze
    /// Is left alone.
    case free
}

/// An app that is open, as the list shows it.
struct BoostApp: Identifiable, Equatable, Sendable {
    /// Bundle identifier, or the path for an app without one. Stable across launches.
    let bundle: String
    let pid: pid_t
    let name: String
    let path: String
    /// Lives in the menu bar and has no icon in the Dock.
    var isInMenuBar = false

    var id: pid_t { pid }

    /// What happens to it as long as the user has not said otherwise. The Finder is the desktop as
    /// much as it is an app, and what sits in the menu bar is mostly there to be at hand.
    var usual: Rule { isInMenuBar || bundle == "com.apple.finder" ? .free : .slow }
}

/// What the module remembers between launches.
struct BoostSettings: Codable, Equatable, Sendable {
    var rules: [String: Rule] = [:]
    var wantsHighPower = false
    var wantsAir = false
    /// Present only while a boost has changed the energy modes.
    var energy: EnergyChange?
    /// What is held back right now. Written before anything else happens, so that a launch after
    /// a crash can let go of it.
    var ledger = Ledger()
}

extension BoostSettings {
    /// A file from before one of the settings existed is still good for the others.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rules = try values.decodeIfPresent([String: Rule].self, forKey: .rules) ?? [:]
        wantsHighPower = try values.decodeIfPresent(Bool.self, forKey: .wantsHighPower) ?? false
        wantsAir = try values.decodeIfPresent(Bool.self, forKey: .wantsAir) ?? false
        energy = try values.decodeIfPresent(EnergyChange.self, forKey: .energy)
        ledger = try values.decodeIfPresent(Ledger.self, forKey: .ledger) ?? Ledger()
    }
}

/// The energy modes before a boost, and what it set.
struct EnergyChange: Codable, Equatable, Sendable {
    var before: EnergyProfile
    var raised: EnergyProfile
}

/// State and behaviour behind Boost: the app in front runs free, the rest waits its turn.
@MainActor
@Observable
public final class BoostModel {
    /// Everything Boost touches outside of the app. Replaced in previews and tests.
    struct World {
        var apps: @MainActor () -> [BoostApp]
        var front: @MainActor () -> pid_t?
        /// The processes of each app, by the app's own.
        var families: @MainActor ([Family.Head]) -> [pid_t: [pid_t]] = { Family.sort(ProcessTable.snapshot(), to: $0) }
        var apply: @MainActor (Restraint, pid_t) -> Bool = { Throttle.apply($0, to: $1) }
        var lift: @MainActor (Restraint, pid_t) -> Void = { Throttle.lift($0, from: $1) }
        var audible: @MainActor () -> Set<pid_t> = { Audible.pids() }
        var gatekeepers: @MainActor () -> Set<pid_t> = { Gatekeepers.pids() }
        var started: @MainActor (pid_t) -> Double? = { Ledger.startTime(of: $0) }
        var guardFrozen: @MainActor ([pid_t]) -> Void = { Lifeline.guardFrozen($0) }
        /// Who has the fast cores since the look before.
        var measure: @Sendable ([Family.Head]) async -> CoreLoad?
        var energy = Energy.probe()
        var energyProfile: @Sendable () async -> EnergyProfile = { await background { Energy.current() } }
        /// Low Power Mode holds the Mac back right now.
        var isSaving: @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
        var setEnergy: @Sendable (EnergyProfile) async -> Bool = { await HelperLine.ask(EnergyCall.set($0)) == true }
        var hasFans = (SystemSensors()?.read("FNum")?.number ?? 0) > 0
        /// Opens a line; the helper holds the fans for as long as it is up.
        var connectFans: @Sendable (_ onLoss: @escaping @Sendable () -> Void) -> HelperLine<FansCall>? = { HelperLine.open(onLoss: $0) }
        /// Calls back whenever another app comes to the front, starts or ends. Returns how to stop.
        var observe: @MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void

        /// The world as it is.
        @MainActor static func real() -> World {
            let meter = CoreMeter()
            return World(apps: { NSWorkspace.shared.runningApplications.compactMap(BoostApp.init).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } },
                         front: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
                         measure: { await meter.look(at: $0) },
                         observe: { changed in
                let center = NSWorkspace.shared.notificationCenter
                let names = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                             NSWorkspace.didTerminateApplicationNotification]
                let tokens = names.map { name in
                    center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { changed() } }
                }
                return { tokens.forEach(center.removeObserver) }
            })
        }
    }

    /// Why an app that should wait does not.
    enum Pardon: Sendable {
        /// It plays or records.
        case sound
        /// Keys and clicks pass through it on their way to every app.
        case keys
    }

    private(set) var isOn = false
    /// What is open, the hardest worker first as of when the page was opened.
    private(set) var apps: [BoostApp] = []
    /// The app the user works with. Stays the same while something without a window of its own is
    /// in front, such as a search field from the menu bar.
    private(set) var front: BoostApp?
    /// What each app is held back with right now.
    private(set) var held: [pid_t: Restraint] = [:]
    private(set) var spared: [pid_t: Pardon] = [:]
    /// Who has the fast cores. Nil until it was looked at twice.
    private(set) var cores: CoreLoad?
    private(set) var wantsHighPower = false
    private(set) var wantsAir = false
    /// The helper runs the fans for this boost.
    private(set) var hasAir = false
    /// Low Power Mode was on and waits until the boost is over.
    private(set) var hasLiftedSaving = false
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<BoostSettings>
    @ObservationIgnored private var settings = BoostSettings()
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored let userName: String?
    @ObservationIgnored private var watch: Hold?
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private var secondLook: Hold?
    @ObservationIgnored private var fans: HelperLine<FansCall>?
    /// Tells the line that is open now from one that was closed before its answer or its loss came.
    @ObservationIgnored private var fansRound = 0
    /// The last change of the energy modes. The next one waits for it.
    @ObservationIgnored private var energyWork: Task<Void, Never>?
    /// Every process that is held back, with what.
    @ObservationIgnored private var processes: [pid_t: Restraint] = [:]
    /// What each app took of the fast cores when the boost began.
    @ObservationIgnored private var before: [pid_t: Double] = [:]
    /// The order of the list, by what each app took when the page was opened. Nil until that is
    /// known. Kept from then on: a list that rearranges itself cannot be clicked.
    @ObservationIgnored private var rank: [pid_t: Double]?

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: .real(), isLive: true)
    }

    init(context: ModuleContext, world: World, isLive: Bool, userName: String? = nil) {
        self.context = context
        self.world = world
        self.isLive = isLive
        self.userName = userName ?? NSFullUserName().split(separator: " ").first.map(String.init)
        store = Store(file: context.directory.appending(path: "boost.json"))
        if isLive { settings = store.load() ?? BoostSettings() }
        wantsHighPower = settings.wantsHighPower && world.energy.hasHigh
        wantsAir = settings.wantsAir && world.hasFans
    }

    // MARK: Lifecycle

    /// Lets go of whatever a previous run did not get to release, e.g. because it crashed.
    public func start() {
        if settings.ledger != Ledger() {
            settings.ledger.release()
            settings.ledger = Ledger()
            save()
        }
        restoreEnergy()
        context.shortcut("boost.toggle", "Boost on or off", icon: .symbol("bolt")) { [weak self] in self?.toggle() }
        context.sample(every: 2, "Reads who has the fast cores every 2 s") { [weak self] in self?.measure() }
    }

    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            noticeEnd?.release()
            secondLook?.release()
            notice = nil
            // By the next time it would be old.
            return cores = nil
        }
        rank = nil
        look()
        // Two looks make a figure. The second one does not wait for the clock.
        measure()
        secondLook?.release()
        secondLook = context.after(0.6) { [weak self] in self?.measure() }
    }

    public func stop() {
        setOn(false)
    }

    // MARK: Boost

    func setOn(_ isOn: Bool) {
        guard isOn != self.isOn else { return }
        self.isOn = isOn
        if isOn {
            before = cores?.families ?? [:]
            let stop = world.observe { [weak self] in self?.enforce() }
            watch = context.hold("Follows the app in front", release: stop)
            raiseEnergy()
            raiseFans()
        } else {
            watch?.release()
            watch = nil
            restoreEnergy()
            dropFans()
        }
        enforce()
    }

    /// From another app, by the keys: the panel is not there to show what happened.
    func toggle() {
        setOn(!isOn)
        context.host.acknowledge()
        context.host.announce(isOn ? front.map { "\($0.name) has the machine." } ?? "Boost is on." : "The boost is over.",
                              detail: isOn ? summary : "Everything runs as usual again.")
    }

    func rule(for app: BoostApp) -> Rule {
        settings.rules[app.bundle] ?? app.usual
    }

    func setRule(_ rule: Rule, for app: BoostApp) {
        settings.rules[app.bundle] = rule == app.usual ? nil : rule
        save()
        enforce()
    }

    /// Brings what is held back in line with what should be: the app in front, whatever plays
    /// sound and whatever the keys pass through run free, the rest follows its rule. Runs on every
    /// change of the app in front, and lets go before it takes hold, so the app the user just
    /// switched to never waits.
    func enforce() {
        look()
        guard isOn || !processes.isEmpty else { return }
        let families = world.families(heads), last = held
        var wanted: [pid_t: Restraint] = [:], held: [pid_t: Restraint] = [:], spared: [pid_t: Pardon] = [:]
        if isOn {
            let audible = world.audible(), gatekeepers = world.gatekeepers(), inFront = world.front()
            for app in apps where app.pid != front?.pid && app.pid != inFront {
                let rule = rule(for: app), family = families[app.pid] ?? [app.pid]
                guard rule != .free else { continue }
                if !audible.isDisjoint(with: family) {
                    spared[app.pid] = .sound
                } else if !gatekeepers.isDisjoint(with: family) {
                    spared[app.pid] = .keys
                } else {
                    let restraint = rule == .freeze ? Restraint.frozen : .background
                    held[app.pid] = restraint
                    family.forEach { wanted[$0] = restraint }
                }
            }
        }
        for (pid, restraint) in processes where wanted[pid] != restraint {
            world.lift(restraint, pid)
            processes[pid] = nil
        }
        // What a slowed app started meanwhile was born slowed, and is on no list of ours.
        for (head, restraint) in last where restraint == .background && held[head] != restraint {
            for pid in families[head] ?? [] where wanted[pid] != restraint { world.lift(restraint, pid) }
        }
        // Written down first: whatever happens after this line, the next launch knows what to undo.
        let fresh = wanted.filter { processes[$0.key] == nil }
        record(processes.merging(fresh) { current, _ in current })
        for (pid, restraint) in fresh where world.apply(restraint, pid) { processes[pid] = restraint }
        record(processes)
        // An app macOS would not let us touch is not called held.
        self.held = held.filter { head, _ in (families[head] ?? [head]).contains { processes[$0] != nil } }
        self.spared = spared
    }

    private var heads: [Family.Head] {
        apps.map { Family.Head(pid: $0.pid, bundle: $0.path.hasSuffix(".app") ? $0.path : nil) }
    }

    private func look() {
        let open = world.apps(), pid = world.front()
        apps = open.enumerated().sorted { (rank?[$0.element.pid] ?? 0, -$0.offset) > (rank?[$1.element.pid] ?? 0, -$1.offset) }.map(\.element)
        front = apps.first { $0.pid == pid && !$0.isInMenuBar } ?? apps.first { $0.pid == front?.pid }
    }

    private func record(_ processes: [pid_t: Restraint]) {
        world.guardFrozen(processes.filter { $0.value == .frozen }.map(\.key))
        settings.ledger.held = processes.sorted { $0.key < $1.key }.compactMap { pid, restraint in
            world.started(pid).map { Ledger.Entry(pid: pid, started: $0, restraint: restraint) }
        }
        save()
    }

    // MARK: Fast cores

    private func measure() {
        let heads = heads
        Task { [weak self, world] in
            guard let load = await world.measure(heads), let self else { return }
            cores = load
            guard rank == nil else { return }
            // To a tenth of a core: what differs by less is not worth another order than the names'.
            rank = load.families.mapValues { ($0 * 10).rounded() }
            look()
        }
    }

    /// Whether a boost holds this app back, now or if it were on.
    private func waits(_ app: BoostApp) -> Bool {
        isOn ? held[app.pid] != nil : app.pid != front?.pid && rule(for: app) != .free
    }

    /// What everything that waits takes of the fast cores, or would have to do without.
    var rest: Double? {
        cores.map { load in apps.filter(waits).reduce(0) { $0 + (load.families[$1.pid] ?? 0) } }
    }

    /// What the same apps took when the boost began. Nil without one, and if nobody looked then.
    var restBefore: Double? {
        isOn && !before.isEmpty ? apps.filter(waits).reduce(0) { $0 + (before[$1.pid] ?? 0) } : nil
    }

    // MARK: Fans

    func setWantsAir(_ isOn: Bool) {
        guard world.hasFans else { return }
        wantsAir = isOn
        settings.wantsAir = isOn
        save()
        guard self.isOn else { return }
        if isOn { raiseFans() } else { dropFans() }
    }

    /// Has the fans run ahead of the heat, so that the Mac does not have to slow itself down. The
    /// helper holds them over a line of its own, next to whatever the fans' own page asks for.
    private func raiseFans() {
        guard isOn, wantsAir, fans == nil else { return }
        guard context.host.root == .on else {
            return show(Headline(title: "Fans need root access.", detail: "The boost is on, the fans stay with macOS.", isAlert: true,
                                 offer: context.host.unlock { [weak self] in self?.raiseFans() }))
        }
        fansRound += 1
        let round = fansRound
        guard let line = world.connectFans({ [weak self] in Task { @MainActor in self?.lostFans(round) } }) else {
            return show(Headline(title: "The helper is out of reach.", detail: "Turn root access off and on again.", isAlert: true))
        }
        fans = line
        Task {
            let report = await line.send(.hold(.cool))
            // Over before it began.
            guard round == fansRound else { return }
            guard report?.state != .held else { return hasAir = true }
            dropFans()
            show(Headline(title: "The fans stay with macOS.", detail: report?.detail ?? "This Mac did not hand them over.", isAlert: true))
        }
    }

    private func dropFans() {
        fansRound += 1
        let line = fans
        fans = nil
        hasAir = false
        line?.close()
    }

    /// The helper gave the fans back on its own judgement, or it is gone.
    private func lostFans(_ round: Int) {
        guard round == fansRound else { return }
        dropFans()
        show(Headline(title: "macOS has the fans again.", detail: "The boost goes on without them.", isAlert: true))
    }

    // MARK: Energy

    func setWantsHighPower(_ isOn: Bool) {
        guard world.energy.hasHigh else { return }
        wantsHighPower = isOn
        settings.wantsHighPower = isOn
        save()
        guard self.isOn else { return }
        // Another wish starts from the modes as the boost found them.
        restoreEnergy()
        raiseEnergy()
    }

    /// A boost and an energy saver pull in opposite directions: Low Power Mode is lifted for as
    /// long as the boost lasts, on the battery and on the adapter, and High Power Mode is switched
    /// on where the Mac has it and the user wants it. Both need root, and both are put back.
    private func raiseEnergy() {
        changeEnergy { [self] in
            let current = await world.energyProfile()
            // The boost may be over by the time macOS has answered.
            guard isOn else { return }
            // What an earlier boost could not put back is still what to go back to.
            let origin = settings.energy.flatMap { $0.raised == current ? $0.before : nil } ?? current
            let target = origin.mapValues { wantsHighPower ? EnergyMode.high : $0 == .low ? .automatic : $0 }
            guard target != current else { return }
            let isSaving = world.isSaving()
            guard context.host.root == .on else {
                // A mode that does not hold the Mac back at the moment is not worth a word.
                guard wantsHighPower || isSaving else { return }
                return show(Headline(title: wantsHighPower ? "High Power Mode needs root access." : "Low Power Mode stays on.",
                                     detail: "It is a setting of the Mac, not of one user.", isAlert: true,
                                     offer: context.host.unlock { [weak self] in self?.raiseEnergy() }))
            }
            // Written down first: whatever happens after this line, the next launch knows what to undo.
            let last = settings.energy
            settings.energy = EnergyChange(before: origin, raised: target)
            save()
            guard await !world.setEnergy(target) else { return hasLiftedSaving = isSaving }
            settings.energy = last
            save()
            show(Headline(title: "The energy mode did not change.", detail: "The helper did not answer. Turn root access off and on again.", isAlert: true))
        }
    }

    private func restoreEnergy() {
        guard settings.energy != nil || energyWork != nil else { return }
        changeEnergy { [self] in
            guard let change = settings.energy else { return }
            hasLiftedSaving = false
            // Somebody chose another mode since. That is newer than what the boost found.
            if await world.energyProfile() == change.raised, await !world.setEnergy(change.before) {
                // Not forgotten: the next launch tries again.
                return show(Headline(title: "The energy mode is still changed.", detail: "Set it back under System Settings › Battery.", isAlert: true))
            }
            settings.energy = nil
            save()
        }
    }

    /// One change at a time, in the order they were asked for, and none of them is left half done
    /// when the module is switched off or the app quits.
    private func changeEnergy(_ work: @escaping @MainActor () async -> Void) {
        let last = energyWork
        energyWork = context.host.finish {
            await last?.value
            await work()
        }
    }

    // MARK: Internals

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeEnd?.release()
        noticeEnd = context.after(8) { [weak self] in self?.notice = nil }
    }

    private func save() {
        guard isLive else { return }
        try? store.save(settings)
    }
}

private extension BoostApp {
    /// Apps with an icon in the Dock, and those of others in the menu bar: what macOS itself keeps
    /// there is no app to anybody.
    init?(_ app: NSRunningApplication) {
        guard app != .current, app.activationPolicy != .prohibited, let path = app.bundleURL?.path ?? app.executableURL?.path else { return nil }
        let bundle = app.bundleIdentifier ?? path, isInMenuBar = app.activationPolicy == .accessory
        guard !isInMenuBar || path.hasSuffix(".app") && !bundle.hasPrefix("com.apple.") && !Location.isSystem(path) else { return nil }
        self.init(bundle: bundle, pid: app.processIdentifier, name: app.localizedName ?? Location.name(of: path), path: path, isInMenuBar: isInMenuBar)
    }
}
