import AppKit
import DesignKit
import ModuleKit
import ForcequitterKit
import ProcessesCore
import ServiceManagement
import UniformTypeIdentifiers

/// State and behaviour behind the panel. Lives on the main actor; blocking work goes through `Engine`.
@MainActor
final class AppModel: ObservableObject {
    enum Tab: Int, CaseIterable, Identifiable {
        case apps, background, system, blocked

        var id: Int { rawValue }
        var title: String { ["Apps", "Background", "System", "Blocked"][rawValue] }
        var symbol: String { ["square.grid.2x2", "menubar.rectangle", "gearshape", "nosign"][rawValue] }
    }

    struct Section: Identifiable {
        let title: String?
        let programs: [Program]
        var id: String { title ?? "" }
    }

    /// The line under the mark: a greeting while idle, otherwise the result of the last action.
    struct Notice: Equatable {
        var title: String
        var detail: String?
        var isWarning = false
        /// Offers to start an app again right after it was force quit.
        var reopen: URL?
    }

    /// What stands between a program and its end, once that is known to be final. Its row says so,
    /// and the sentinel stops trying where trying is pointless.
    struct Diagnosis: Equatable {
        let obstacle: Obstacle
        let guardian: String?

        /// Short form for a list row.
        var label: String {
            obstacle == .systemExtension ? "System extension, off only in System Settings"
                : "Protected" + (guardian.map { " by \($0)" } ?? "")
        }

        /// Long form for the tooltip.
        var explanation: String {
            if obstacle == .systemExtension {
                return "macOS starts and supervises system extensions itself. Switch this one off under Login Items & Extensions in System Settings, or remove the app it belongs to."
            }
            if guardian == Guardian.system { return "macOS does not let anyone end this process, root included." }
            return "\(guardian ?? "A security extension") vetoes every signal to this program, also from root. Only its own uninstaller or its management console can switch it off."
        }
    }

    /// One program of an action, with what became of it.
    struct Report {
        let program: Program
        let outcome: Outcome
        /// Its interface is gone although other processes of it remain.
        var lostFrontend = false
    }

    /// Fixed content for previews and screenshots.
    struct Fixture {
        var programs: [Program] = []
        var rules: [BlockRule] = []
        var diagnoses: [Program.ID: Diagnosis] = [:]
        var root = RootAccess.State.off
        var tab = Tab.apps
        var query = ""
        var selection: Set<Program.ID> = []
        var notice: Notice?
        var userName = "jexnator"
    }

    @Published private(set) var programs: [Program] = []
    @Published private(set) var rules: [BlockRule]
    @Published private(set) var root: RootAccess.State
    @Published private(set) var launchesAtLogin: Bool
    @Published private(set) var notice: Notice?
    @Published private(set) var diagnoses: [Program.ID: Diagnosis] = [:]
    @Published private(set) var isBusy = false
    /// Counts finished actions; the mark turns once for each.
    @Published private(set) var pulse = 0
    /// Highlighted by the keyboard; the target of an action while nothing is ticked.
    @Published private(set) var cursor: Program.ID?
    @Published var selection: Set<Program.ID> = []
    @Published var tab = Tab.apps {
        didSet { if tab != oldValue { selection = []; cursor = nil; anchor = nil } }
    }
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            let rows = visible
            cursor = query.isEmpty ? nil : rows.first?.id
            // Only what is on screen can be ticked, so nothing is ever ended unseen.
            selection.formIntersection(rows.map(\.id))
        }
    }

    /// Called when a blocked program tried to start and was stopped; the status item flashes.
    var onStrike: (() -> Void)?
    /// Called when the panel should come back, after a system dialog took its place.
    var onReveal: (() -> Void)?

    private let isLive: Bool
    private let greeting: String
    private let blocklist: Blocklist
    private lazy var sentinel = Sentinel { [weak self] target in
        Task { @MainActor in self?.strike(target, rule: target.path) }
    }
    private var timer: Timer?
    private var noticeExpiry: Task<Void, Never>?
    private var isOpen = false
    /// Row of the last plain click; a shift-click selects everything from here to there.
    private var anchor: Program.ID?
    private var hasActed = UserDefaults.standard.bool(forKey: "hasActed")

    private static let ownRoot = ProcessTable.path(of: getpid()).map(Location.root(of:))

    init(fixture: Fixture? = nil, blocklist: Blocklist = Blocklist()) {
        isLive = fixture == nil
        self.blocklist = blocklist
        let name = fixture?.userName ?? NSFullUserName().split(separator: " ").first.map(String.init)
        greeting = name.map { "Who has to go, \($0)?" } ?? "Who has to go?"
        rules = fixture?.rules ?? blocklist.load()
        root = fixture?.root ?? RootAccess.state
        launchesAtLogin = fixture == nil && SMAppService.mainApp.status == .enabled
        if let fixture {
            programs = fixture.programs
            diagnoses = fixture.diagnoses
            tab = fixture.tab
            query = fixture.query
            selection = fixture.selection
            notice = fixture.notice
            hasActed = fixture.notice != nil
        }
    }

    /// Undoes everything Forcequitter changed on this Mac: `Forcequitter --reset`, used by `make uninstall`.
    /// Disabled launchd jobs would otherwise stay disabled with nothing left to enable them.
    static func reset() {
        let blocklist = Blocklist()
        let services = blocklist.load().flatMap(\.services)
        services.filter { $0.domain != Launchd.systemDomain }.forEach(Launchd.restore)
        let system = services.filter { $0.domain == Launchd.systemDomain }
        if !system.isEmpty, case .failure = RootAccess.send(ProcessesCall.restore(system)) {
            let commands = system.map { "sudo launchctl enable \($0.domain)/\($0.label)" }.joined(separator: "\n")
            FileHandle.standardError.write(Data("Root access is off. Enable these jobs yourself:\n\(commands)\n".utf8))
        }
        try? blocklist.save([])
        _ = RootAccess.disable()
        try? SMAppService.mainApp.unregister()
    }

    // MARK: Lifecycle

    /// Arms the block list. Runs for the whole life of the app, with or without the panel.
    func start() {
        guard isLive else { return }
        sentinel.watch(rules.map(\.target))
        // The sentinel matches by path. This catches a blocked bundle that starts from somewhere else.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { self?.judge(bundleID: bundleID, pid: pid) }
        }
    }

    func panelDidOpen() {
        isOpen = true
        guard isLive else { return }
        // Synchronous on purpose (a few milliseconds): the first frame already shows the real list.
        apply(Self.snapshot())
        refreshStatus()
        timer = .scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    func panelDidClose() {
        isOpen = false
        timer?.invalidate()
        timer = nil
        query = ""
        selection = []
        cursor = nil
        anchor = nil
        notice = nil
        // Nothing is held or computed while the panel is closed.
        if isLive { programs = [] }
    }

    // MARK: Derived state

    /// Rows of the current tab. A search spans all tabs, so a name is found wherever it runs.
    var sections: [Section] {
        guard tab != .blocked else { return [] }
        let needle = query.trimmingCharacters(in: .whitespaces)
        func section(_ title: String?, _ kind: Program.Kind) -> Section {
            Section(title: title, programs: programs.filter {
                $0.kind == kind && (needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle)
                    || $0.id.localizedCaseInsensitiveContains(needle))
            })
        }
        let agents = section("Menu bar & agents", .agent), processes = section("Processes", .process)
        let all: [Section]
        switch (needle.isEmpty, tab) {
        case (true, .apps): all = [section(nil, .app)]
        case (true, .background): all = [agents, processes]
        case (true, _): all = [section(nil, .system)]
        case (false, _): all = [section("Apps", .app), agents, processes, section("System", .system)]
        }
        return all.filter { !$0.programs.isEmpty }
    }

    var visible: [Program] { sections.flatMap(\.programs) }

    var visibleRules: [BlockRule] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return rules.filter { needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle) }
    }

    /// What an action applies to: the ticked rows, or the highlighted one while nothing is ticked.
    /// Always taken from what is on screen.
    var chosen: [Program] {
        visible.filter { selection.isEmpty ? $0.id == cursor : selection.contains($0.id) }
    }

    var canAct: Bool { !isBusy && !chosen.isEmpty }

    var headline: Notice {
        if let notice { return notice }
        if tab == .blocked {
            guard !rules.isEmpty else {
                return Notice(title: "Nothing is blocked.", detail: "Tick a program and press Block to keep it out.")
            }
            return Notice(title: rules.count == 1 ? "1 program stays out." : "\(rules.count) programs stay out.",
                          detail: launchesAtLogin ? nil : "Blocks hold while Forcequitter runs. Turn on Launch at Login.")
        }
        if root == .needsApproval {
            return Notice(title: greeting, detail: "Root access waits for your approval in System Settings.")
        }
        return Notice(title: greeting, detail: hasActed ? nil : "Tick what should go, then quit or block it.")
    }

    func isRunning(_ rule: BlockRule) -> Bool {
        programs.contains { $0.id == rule.id }
    }

    // MARK: Selection

    /// A click ticks or unticks one row; with shift held it ticks the whole range since the last click.
    func toggle(_ program: Program, extending: Bool = false) {
        guard !program.isProtected else {
            return show(Notice(title: "\(program.name) stays.", detail: "Your login session would end with it.", isWarning: true))
        }
        cursor = nil
        let rows = visible
        if extending, let from = rows.firstIndex(where: { $0.id == anchor }), let to = rows.firstIndex(where: { $0.id == program.id }) {
            selection.formUnion(rows[min(from, to)...max(from, to)].filter { !$0.isProtected }.map(\.id))
        } else {
            if selection.remove(program.id) == nil { selection.insert(program.id) }
            anchor = program.id
        }
    }

    /// Ticks every row on screen: the current tab, or all search results.
    func selectAll() {
        cursor = nil
        selection = Set(visible.filter { !$0.isProtected }.map(\.id))
    }

    /// Moves the keyboard highlight; with shift held, the rows passed are ticked along the way.
    func moveCursor(by step: Int, extending: Bool = false) {
        let rows = visible
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == cursor }
        let index = min(max(current.map { $0 + step } ?? (step > 0 ? 0 : rows.count - 1), 0), rows.count - 1)
        if extending {
            selection.formUnion([current.map { rows[$0] }, rows[index]].compactMap { $0 }.filter { !$0.isProtected }.map(\.id))
        }
        cursor = rows[index].id
    }

    /// Escape peels off one layer at a time; false means there was nothing left to clear.
    func clearInput() -> Bool {
        if !query.isEmpty {
            query = ""
        } else if !selection.isEmpty || cursor != nil {
            selection = []
            cursor = nil
            anchor = nil
        } else {
            return false
        }
        return true
    }

    // MARK: Actions

    /// Force quits the chosen programs, or blocks them for good.
    func terminate(_ verdict: Verdict) {
        guard !isBusy else { return }
        var victims = chosen.filter { !$0.isProtected }
        if verdict == .block {
            let blockable = victims.filter { !$0.isSystem }
            if blockable.isEmpty, !victims.isEmpty {
                return show(Notice(title: "macOS itself cannot be blocked.",
                                   detail: "You can force quit it; macOS restarts what it needs.", isWarning: true))
            }
            victims = blockable
        }
        guard !victims.isEmpty else { return }
        run(victims.map { ($0, Self.bundleID(of: $0)) }, verdict)
    }

    /// Blocks a program that is not running, picked from disk.
    func blockFromDisk() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application, .unixExecutable]
        panel.message = "Choose a program to keep from running."
        panel.prompt = "Block"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, let canonical = realpath(url.path, nil) else { return }
        defer { free(canonical) }
        // The kernel reports canonical paths, so rules have to be stored in the same form.
        let path = String(cString: canonical)
        let root = Location.root(of: Location.isBundle(path) ? path + "/" : path)
        guard Target(path: root).isValid, !Location.isSystem(root), root != Self.ownRoot else {
            return show(Notice(title: "That one cannot be blocked.", detail: "It is part of macOS or of Forcequitter.", isWarning: true))
        }
        let program = programs.first { $0.id == root }
            ?? Program(id: root, name: Location.name(of: root), kind: .process, processes: [])
        tab = .blocked
        run([(program, Bundle(path: root)?.bundleIdentifier)], .block)
        // The file dialog closed the panel; bring it back so the new rule is seen.
        onReveal?()
    }

    func unblock(_ rule: BlockRule) {
        rules.removeAll { $0.id == rule.id }
        save()
        sentinel.watch(rules.map(\.target))
        let system = rule.services.filter { $0.domain == Launchd.systemDomain }
        let session = rule.services.filter { $0.domain != Launchd.systemDomain }
        let escalate = root == .on
        Task {
            await Engine.run {
                session.forEach(Launchd.restore)
                if escalate, !system.isEmpty { _ = RootAccess.send(ProcessesCall.restore(system)) }
            }
            let stuck = !system.isEmpty && !escalate
            show(Notice(title: "\(rule.name) may run again.",
                        detail: stuck ? "Its system service stays disabled until root access is on." : nil, isWarning: stuck))
        }
    }

    func reopen(_ url: URL) {
        notice = nil
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func toggleLaunchAtLogin() {
        do {
            if launchesAtLogin { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            show(Notice(title: "Launch at Login failed.", detail: error.localizedDescription, isWarning: true))
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// The lock in the header: explains the state, and turns root access on if it is off.
    func rootPressed() {
        if root == .on {
            show(Notice(title: "Root access is on.", detail: "Turn it off from the menu at the top left."))
        } else {
            switchRoot()
        }
    }

    func switchRoot() {
        switch root {
        case .unavailable:
            show(Notice(title: "This build has no root access.",
                        detail: "Sign it with a developer certificate, see the README.", isWarning: true))
        case .on:
            root = RootAccess.disable()
            show(Notice(title: "Root access is off."))
        case .off, .needsApproval:
            root = RootAccess.enable()
            if root == .on {
                sentinel.watch(rules.map(\.target))
                show(Notice(title: "Root access is on."))
            } else {
                // Only the user can approve a root helper; macOS asks for Touch ID or the password there.
                RootAccess.openSettings()
            }
        }
    }

    // MARK: Internals

    private func run(_ victims: [(program: Program, bundleID: String?)], _ verdict: Verdict) {
        isBusy = true
        selection = []
        cursor = nil
        let escalate = root == .on
        Task {
            var results: [Report] = []
            for (program, bundleID) in victims {
                let target = program.target
                let outcome = await Engine.run { Engine.terminate(target, verdict, escalate: escalate) }
                results.append(Report(program: program, outcome: outcome))
                record(outcome, for: program.id)
                guard verdict == .block else { continue }
                if let index = rules.firstIndex(where: { $0.id == program.id }) {
                    rules[index].services += outcome.services.filter { !rules[index].services.contains($0) }
                } else {
                    rules.append(BlockRule(target: target, name: program.name, bundleID: bundleID, services: outcome.services))
                    rules.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                }
            }
            if verdict == .block {
                save()
                sentinel.watch(rules.map(\.target))
            }
            if !hasActed {
                hasActed = true
                UserDefaults.standard.set(true, forKey: "hasActed")
            }
            await refresh()
            // A program that had an interface and is now listed without one has left the menu bar,
            // whatever else of it is still running.
            for index in results.indices where results[index].outcome.remaining > 0 {
                let before = results[index].program
                let now = programs.first { $0.id == before.id }
                results[index].lostFrontend = (before.kind == .app || before.kind == .agent) && now?.kind == .process
            }
            isBusy = false
            pulse += 1
            // On a Force Touch trackpad the kill is felt, not just seen.
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            show(Self.notice(for: results, verdict, root: root))
        }
    }

    /// Ends a blocked program that showed up again and counts the attempt.
    private func strike(_ target: Target, rule id: String) {
        // A program that is known to be shielded is left alone: another signal changes nothing.
        guard rules.contains(where: { $0.id == id }), diagnoses[id] == nil else { return }
        let escalate = root == .on
        Task {
            let outcome = await Engine.run { Engine.terminate(target, .block, escalate: escalate) }
            // The rule may have been lifted while the kill was running.
            guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
            record(outcome, for: id)
            let name = rules[index].name
            rules[index].services += outcome.services.filter { !rules[index].services.contains($0) }
            if outcome.remaining == 0 {
                rules[index].strikes += 1
                onStrike?()
            }
            save()
            guard isOpen else { return }
            await refresh()
            // Announce it only if the rule still stands; a newer message must not be overwritten by old news.
            if outcome.remaining == 0, rules.contains(where: { $0.id == id }) {
                show(Notice(title: "\(name) tried to start.", detail: "Stopped."))
            }
        }
    }

    private func judge(bundleID: String, pid: pid_t) {
        guard let rule = rules.first(where: { $0.bundleID == bundleID }),
              let path = ProcessTable.path(of: pid), !rule.target.contains(path) else { return }
        strike(Target(path: Location.root(of: path)), rule: rule.id)
    }

    private func refresh() async {
        let frontends = Self.frontends(), own = Self.ownRoot
        let fresh = await Engine.run { Program.group(ProcessTable.snapshot(), frontends: frontends, excluding: own) }
        guard isOpen else { return }
        apply(fresh)
        refreshStatus()
    }

    private func apply(_ fresh: [Program]) {
        // Publishing an identical list would redraw every row for nothing.
        guard fresh != programs else { return }
        programs = fresh
        let alive = Set(fresh.map(\.id))
        selection.formIntersection(alive)
        if let cursor, !alive.contains(cursor) { self.cursor = nil }
    }

    private func refreshStatus() {
        let state = RootAccess.state
        if state != root {
            // Root just arrived: judge again what was out of reach before.
            diagnoses.removeAll()
            if state == .on { sentinel.watch(rules.map(\.target)) }
            root = state
        }
        let atLogin = SMAppService.mainApp.status == .enabled
        if atLogin != launchesAtLogin { launchesAtLogin = atLogin }
    }

    /// Remembers an obstacle that no further attempt will change, and forgets it once the program is gone.
    private func record(_ outcome: Outcome, for id: Program.ID) {
        switch outcome.obstacle {
        case .shielded?, .systemExtension?: diagnoses[id] = Diagnosis(obstacle: outcome.obstacle!, guardian: outcome.guardian)
        default: diagnoses[id] = nil
        }
    }

    private func save() {
        do {
            try blocklist.save(rules)
        } catch {
            show(Notice(title: "The block list could not be saved.", detail: error.localizedDescription, isWarning: true))
        }
    }

    private func show(_ notice: Notice) {
        self.notice = notice
        noticeExpiry?.cancel()
        noticeExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(notice.isWarning ? 8 : 5))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    private static func snapshot() -> [Program] {
        Program.group(ProcessTable.snapshot(), frontends: frontends(), excluding: ownRoot)
    }

    private static func frontends() -> [pid_t: Frontend] {
        NSWorkspace.shared.runningApplications.reduce(into: [:]) { result, app in
            let role: Frontend.Role = switch app.activationPolicy {
            case .regular: .regular
            case .accessory: .accessory
            default: .background
            }
            result[app.processIdentifier] = Frontend(role: role, name: app.localizedName)
        }
    }

    /// Identifier of the bundle's main executable, read from the running app so no file has to be opened.
    private static func bundleID(of program: Program) -> String? {
        program.processes.sorted { $0.path.count < $1.path.count }.lazy
            .compactMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }.first
    }

    /// Puts the result of an action into one headline and one line of explanation.
    static func notice(for results: [Report], _ verdict: Verdict, root: RootAccess.State) -> Notice {
        let stubborn = results.filter { $0.outcome.remaining > 0 }
        guard let first = stubborn.first else {
            guard results.count == 1, let program = results.first?.program else {
                return Notice(title: "\(results.count) programs \(verdict == .block ? "stay out" : "are gone").")
            }
            if verdict == .block {
                return Notice(title: "\(program.name) stays out.", detail: "It gets stopped whenever it tries to start.")
            }
            if program.isSystem {
                return Notice(title: "\(program.name) was force quit.", detail: "macOS restarts it if it is needed.")
            }
            return Notice(title: "\(program.name) is gone.", reopen: program.kind == .app ? URL(fileURLWithPath: program.id) : nil)
        }
        guard stubborn.count == 1 else {
            return Notice(title: "\(stubborn.count) programs resist.", detail: reason(first.outcome, root: root, plural: false), isWarning: true)
        }
        let name = first.program.name, outcome = first.outcome
        if first.lostFrontend {
            let count = outcome.remaining == 1 ? "1 process remains" : "\(outcome.remaining) processes remain"
            return Notice(title: "\(name) left the menu bar.",
                          detail: "\(count) in the background. " + reason(outcome, root: root, plural: outcome.remaining > 1), isWarning: true)
        }
        var detail = reason(outcome, root: root, plural: false)
        let title: String
        switch outcome.obstacle {
        case .shielded?:
            title = "\(name) is protected."
            if outcome.guardian != Guardian.system {
                // Blocking still disabled its launchd job; the running copy just cannot be ended.
                detail += verdict == .block && !outcome.services.isEmpty ? " Its launch job is off from the next login."
                    : " Only its own uninstaller can stop it."
            }
        case .systemExtension?:
            title = "\(name) is a system extension."
        default:
            title = "\(name) resists."
            if outcome.obstacle == .revived || outcome.obstacle == nil, verdict != .block { detail += " Block it to keep it out." }
        }
        return Notice(title: title, detail: detail, isWarning: true)
    }

    /// Why a program is still there, in a sentence.
    private static func reason(_ outcome: Outcome, root: RootAccess.State, plural: Bool) -> String {
        let (it, runs, them) = plural ? ("They", "run", "them") : ("It", "runs", "it")
        switch outcome.obstacle {
        case .shielded?:
            guard let guardian = outcome.guardian else { return "A security extension vetoes the kill." }
            return guardian == Guardian.system ? "macOS does not let anyone end \(them)." : "\(guardian) vetoes the kill."
        case .systemExtension?:
            return "macOS runs \(them). Switch \(them) off under Login Items & Extensions."
        case .unreachable?:
            return "The root helper did not answer. Turn root access off and on again."
        case .privilege?:
            return root == .unavailable ? "\(it) \(runs) as root, and this build has no root access."
                : "\(it) \(runs) as root. Unlock root access at the top right."
        case .revived?, nil:
            return "Something keeps restarting \(them)."
        }
    }
}
