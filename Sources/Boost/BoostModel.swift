import AppKit
import BoostCore
import ForcequitterKit
import ModuleKit
import Observation
import ProcessesCore

/// What happens to an app while another one has the machine.
enum Rule: String, Codable, CaseIterable, Sendable {
    /// Keeps running on the efficiency cores, with low priority for disk and network.
    case slow
    /// Stops completely and keeps its memory. Wakes up the moment it comes to the front.
    case freeze
    /// Is left alone.
    case free
}

/// An app with windows, as the list shows it.
struct BoostApp: Identifiable, Equatable, Sendable {
    /// Bundle identifier, or the path for an app without one. Stable across launches.
    let id: String
    let pid: pid_t
    let name: String
    let path: String
}

/// What the module remembers between launches.
struct BoostSettings: Codable, Equatable, Sendable {
    var rules: [String: Rule] = [:]
    var wantsHighPower = false
    /// The energy mode as it was before a boost changed it. Present only while it is changed.
    var energyBefore: EnergyMode?
    /// What is held back right now. Written before anything else happens, so that a launch after
    /// a crash can let go of it.
    var ledger = Ledger()
}

/// State and behaviour behind Boost: the app in front runs free, the rest waits its turn.
@MainActor
@Observable
public final class BoostModel {
    /// Everything Boost touches outside of the app. Replaced in previews and tests.
    struct World {
        var apps: @MainActor () -> [BoostApp]
        var front: @MainActor () -> pid_t?
        var family: @MainActor (BoostApp) -> [pid_t]
        var apply: @MainActor (Restraint, pid_t) -> Bool = { Throttle.apply($0, to: $1) }
        var lift: @MainActor (Restraint, pid_t) -> Void = { Throttle.lift($0, from: $1) }
        var audible: @MainActor () -> Set<pid_t> = { Audible.pids() }
        var started: @MainActor (pid_t) -> Double? = { Ledger.startTime(of: $0) }
        var guardFrozen: @MainActor ([pid_t]) -> Void = { Lifeline.guardFrozen($0) }
        var energy = Energy.probe()
        var energyMode: @Sendable () async -> EnergyMode = {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: Energy.current()) }
            }
        }
        var setEnergy: @Sendable (EnergyMode) async -> Bool = { mode in
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: (try? RootAccess.send(BoostCall.energy(mode)).get()) == true)
                }
            }
        }
        /// Calls back whenever another app comes to the front, starts or ends. Returns how to stop.
        var observe: @MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void

        /// The world as it is.
        @MainActor static func real() -> World {
            World(apps: {
                NSWorkspace.shared.runningApplications.compactMap { app in
                    guard app.activationPolicy == .regular, app != .current, let path = app.bundleURL?.path ?? app.executableURL?.path else { return nil }
                    return BoostApp(id: app.bundleIdentifier ?? path, pid: app.processIdentifier, name: app.localizedName ?? Location.name(of: path), path: path)
                }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }, front: {
                NSWorkspace.shared.frontmostApplication?.processIdentifier
            }, family: { app in
                Family.pids(of: app.pid, bundle: app.path.hasSuffix(".app") ? app.path : nil, in: ProcessTable.snapshot())
            }, observe: { changed in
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

    private(set) var isOn = false
    private(set) var apps: [BoostApp] = []
    private(set) var front: BoostApp?
    /// What each app is held back with right now, by its identifier.
    private(set) var held: [String: Restraint] = [:]
    /// Apps that would be held back but are playing or recording sound.
    private(set) var spared: Set<String> = []
    private(set) var wantsHighPower = false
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
    /// Every process that is held back, with what.
    @ObservationIgnored private var processes: [pid_t: Restraint] = [:]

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
    }

    // MARK: Lifecycle

    /// Lets go of whatever a previous run did not get to release, e.g. because it crashed.
    public func start() {
        settings.ledger.release()
        settings.ledger = Ledger()
        if let before = settings.energyBefore { restoreEnergy(to: before) }
        save()
    }

    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            noticeEnd?.release()
            return notice = nil
        }
        look()
    }

    public func stop() {
        setOn(false)
    }

    // MARK: Boost

    func setOn(_ isOn: Bool) {
        guard isOn != self.isOn else { return }
        self.isOn = isOn
        if isOn {
            let stop = world.observe { [weak self] in self?.enforce() }
            watch = context.hold("Follows the app in front", release: stop)
            raiseEnergy()
        } else {
            watch?.release()
            watch = nil
            if let before = settings.energyBefore { restoreEnergy(to: before) }
        }
        enforce()
    }

    func rule(for app: BoostApp) -> Rule {
        settings.rules[app.id] ?? .slow
    }

    func setRule(_ rule: Rule, for app: BoostApp) {
        settings.rules[app.id] = rule == .slow ? nil : rule
        save()
        enforce()
    }

    /// Brings what is held back in line with what should be: the app in front and everything that
    /// plays sound run free, the rest follows its rule. Runs on every change of the app in front,
    /// and lets go before it takes hold, so the app the user just switched to never waits.
    func enforce() {
        look()
        var wanted: [pid_t: Restraint] = [:], held: [String: Restraint] = [:], spared: Set<String> = []
        if isOn {
            let audible = world.audible()
            for app in apps where app.pid != front?.pid {
                let rule = rule(for: app)
                guard rule != .free else { continue }
                let family = world.family(app)
                guard audible.isDisjoint(with: family) else {
                    spared.insert(app.id)
                    continue
                }
                held[app.id] = rule == .freeze ? .frozen : .background
                family.forEach { wanted[$0] = held[app.id] }
            }
        }
        for (pid, restraint) in processes where wanted[pid] != restraint {
            world.lift(restraint, pid)
            processes[pid] = nil
        }
        // Written down first: whatever happens after this line, the next launch knows what to undo.
        let fresh = wanted.filter { processes[$0.key] == nil }
        record(processes.merging(fresh) { current, _ in current })
        for (pid, restraint) in fresh where world.apply(restraint, pid) { processes[pid] = restraint }
        record(processes)
        self.held = held.filter { app, _ in apps.contains { $0.id == app } }
        self.spared = spared
    }

    private func look() {
        apps = world.apps()
        let pid = world.front()
        front = apps.first { $0.pid == pid }
    }

    private func record(_ processes: [pid_t: Restraint]) {
        world.guardFrozen(processes.filter { $0.value == .frozen }.map(\.key))
        settings.ledger.held = processes.sorted { $0.key < $1.key }.compactMap { pid, restraint in
            world.started(pid).map { Ledger.Entry(pid: pid, started: $0, restraint: restraint) }
        }
        save()
    }

    // MARK: Energy

    func setWantsHighPower(_ isOn: Bool) {
        guard world.energy.hasHigh else { return }
        wantsHighPower = isOn
        settings.wantsHighPower = isOn
        save()
        guard self.isOn else { return }
        if isOn { raiseEnergy() } else if let before = settings.energyBefore { restoreEnergy(to: before) }
    }

    /// A boost and an energy saver pull in opposite directions: Low Power Mode is lifted for as
    /// long as the boost lasts, and High Power Mode is switched on where the Mac has it and the
    /// user wants it. Both need root, and both are put back afterwards.
    private func raiseEnergy() {
        let wantsHigh = wantsHighPower
        Task { [world] in
            let current = await world.energyMode()
            let target: EnergyMode = wantsHigh ? .high : current == .low ? .automatic : current
            guard target != current else { return }
            guard context.host.root == .on else {
                return show(Headline(title: current == .low ? "Low Power Mode stays on." : "High Power Mode needs root access.",
                                     detail: "Energy modes belong to the Mac. Unlock root access at the top right.", isAlert: true))
            }
            if settings.energyBefore == nil { settings.energyBefore = current }
            save()
            guard await !world.setEnergy(target) else { return }
            settings.energyBefore = nil
            save()
            show(Headline(title: "The energy mode did not change.", detail: "The helper did not answer. Turn root access off and on again.", isAlert: true))
        }
    }

    private func restoreEnergy(to mode: EnergyMode) {
        settings.energyBefore = nil
        save()
        Task { [world] in
            guard await !world.setEnergy(mode) else { return }
            show(Headline(title: "The energy mode is still changed.", detail: "Set it back under System Settings › Battery.", isAlert: true))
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
