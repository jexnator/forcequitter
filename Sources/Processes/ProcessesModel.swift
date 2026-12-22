import AppKit
import ForcequitterKit
import ModuleKit
import Observation
import ProcessesCore
import UniformTypeIdentifiers

/// State and behaviour behind the process lists. Lives on the main actor; blocking work goes through `Engine`.
@MainActor
@Observable
public final class ProcessesModel {
    enum Tab: Int, CaseIterable, Identifiable {
        case apps, background, system, blocked, ended

        var id: Int { rawValue }
        var title: String { ["Apps", "Background", "System", "Blocked", "Ended"][rawValue] }
        var symbol: String { ["square.grid.2x2", "menubar.rectangle", "gearshape", "nosign", "arrow.counterclockwise"][rawValue] }
    }

    struct Section: Identifiable {
        let title: String
        let programs: [Program]
        var id: String { title }
    }

    /// What the lists are sorted by.
    enum Order: String, CaseIterable, Sendable {
        case name, load, memory
    }

    /// The line under the mark: a greeting while idle, otherwise the result of the last action.
    struct Notice: Equatable, Sendable {
        /// What can be done about it, right there.
        enum Offer: Equatable, Sendable {
            /// Starts a program again that was just force quit, by the path it is noted under.
            case restart(Program.ID)
            /// Unlocks root access and does what was asked once more.
            case unlock
            /// Puts the highlight on a program.
            case show(Program.ID)
            case launchAtLogin
            /// Leads to where an app goes together with all it left on the Mac.
            case uninstall(Program.ID)
            /// Opens System Settings, where root access waits for its approval.
            case approve
        }

        var title: String
        var detail: String?
        var isWarning = false
        var offer: Offer?
    }

    /// What stands between a program and its end, once that is known to be final. Its row says so,
    /// and the sentinel stops trying where trying is pointless.
    struct Diagnosis: Equatable, Sendable {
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

    /// Fixed content for previews and tests.
    struct Fixture: Sendable {
        var programs: [Program] = []
        var rules: [BlockRule] = []
        var ended: [Ended] = []
        var diagnoses: [Program.ID: Diagnosis] = [:]
        var loads: [Program.ID: Load] = [:]
        var hung: Set<Program.ID> = []
        var order = Order.name
        var tab = Tab.apps
        var query = ""
        var selection: Set<Program.ID> = []
        var notice: Notice?
        var userName = "jexnator"
    }

    private(set) var programs: [Program] = []
    private(set) var rules: [BlockRule]
    /// What was force quit since the Mac started and is not back yet, the latest first.
    private(set) var ended: [Ended]
    /// Such programs that did not come back when they were started again: the jobs that did not
    /// load, and why. Empty if all of them did and the app still did not open.
    private(set) var failures: [Ended.ID: [Refusal]] = [:]
    /// What each program takes of the Mac, as far as it may be read.
    private(set) var loads: [Program.ID: Load] = [:]
    /// Apps that do not answer.
    private(set) var hung: Set<Program.ID> = []
    /// Programs that keep a good part of a processor core to themselves.
    private(set) var busy: Set<Program.ID> = []
    private(set) var order: Order
    private(set) var notice: Notice?
    private(set) var diagnoses: [Program.ID: Diagnosis] = [:]
    private(set) var isBusy = false
    /// Highlighted by the keyboard; the target of an action while nothing is ticked.
    private(set) var cursor: Program.ID?
    var selection: Set<Program.ID> = []
    var tab = Tab.apps {
        didSet { if tab != oldValue { selection = []; cursor = nil; anchor = nil } }
    }
    public var query = "" {
        didSet {
            guard query != oldValue else { return }
            let rows = visible
            cursor = query.isEmpty ? nil : rows.first?.id
            // Only what is on screen can be ticked, so nothing is ever ended unseen.
            selection.formIntersection(rows.map(\.id))
        }
    }
    private var hasActed = UserDefaults.standard.bool(forKey: "hasActed")
    /// The pointer is over the list.
    @ObservationIgnored var isPointed = false
    /// What runs as the last look found it, sorted by name.
    @ObservationIgnored private var found: [Program] = []
    /// The rows have yet to be put into the order that was asked for.
    @ObservationIgnored private var isUnsorted = true
    @ObservationIgnored private var meter = LoadMeter()
    @ObservationIgnored private var strains = Streak<Program.ID>()
    @ObservationIgnored private var lapses = Streak<Program.ID>()
    @ObservationIgnored private var isListening = false
    /// Does what root access was missing for once more.
    @ObservationIgnored private var retry: (@MainActor () -> Void)?

    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private let greeting: String
    @ObservationIgnored private let blocklist: Blocklist
    @ObservationIgnored private let endings: Endings
    @ObservationIgnored private lazy var sentinel = Sentinel { [weak self] target in
        Task { @MainActor in self?.strike(target, rule: target.path) }
    }
    /// Held while something is blocked; without a rule the module keeps nothing alive.
    @ObservationIgnored private var guardDuty: Hold?
    @ObservationIgnored private var noticeExpiry: Hold?
    @ObservationIgnored private var isOpen = false
    /// Row of the last plain click; a shift-click selects everything from here to there.
    @ObservationIgnored private var anchor: Program.ID?
    /// Rules with a strike under way, and whether the program showed up again in the meantime.
    @ObservationIgnored private var strikes: [String: Bool] = [:]

    private static let ownRoot = Executable.path(of: getpid()).map(Location.root(of:))

    private var host: ModuleHost { context.host }
    var hasRoot: Bool { host.root == .on }

    public convenience init(context: ModuleContext) {
        self.init(context: context, fixture: nil)
    }

    init(context: ModuleContext, fixture: Fixture?) {
        self.context = context
        isLive = fixture == nil
        blocklist = Blocklist(file: context.directory.appending(path: "blocklist.json"))
        endings = Endings(file: context.directory.appending(path: "ended.json"))
        ended = fixture?.ended ?? endings.load()
        let name = fixture?.userName ?? NSFullUserName().split(separator: " ").first.map(String.init)
        greeting = name.map { "Who has to go, \($0)?" } ?? "Who has to go?"
        rules = fixture?.rules ?? blocklist.load()
        order = fixture?.order ?? Self.usualOrder
        if let fixture {
            loads = fixture.loads
            hung = fixture.hung
            busy = strained
            found = fixture.programs
            programs = arranged(found)
            diagnoses = fixture.diagnoses
            tab = fixture.tab
            query = fixture.query
            selection = fixture.selection
            notice = fixture.notice
            hasActed = fixture.notice != nil
        }
    }

    /// Lifts every block: part of `Forcequitter --reset`, used by `make uninstall`.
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
    }

    // MARK: Lifecycle

    /// Arms the block list. From here on the module reacts to events, with or without the panel.
    public func start() {
        guard isLive else { return }
        rearm()
        // Root access arrived or left: judge again what was out of reach before.
        context.track({ [host] in host.root }) { [weak self] state in
            guard let self else { return }
            diagnoses.removeAll()
            if state == .on { sentinel.watch(rules.map(\.target)) }
        }
        context.sample(every: 2, "Refreshes the list every 2 s") { [weak self] in
            Task { await self?.refresh() }
        }
    }

    public func attention(_ isOnScreen: Bool) {
        isOpen = isOnScreen
        if isOnScreen {
            guard isLive else { return }
            (order, isUnsorted) = (Self.usualOrder, true)
            (meter, strains, lapses) = (LoadMeter(), Streak(), Streak())
            // Synchronous on purpose (a few milliseconds): the first frame already shows the real list.
            let first = Engine.look(Self.frontends(), excluding: Self.ownRoot, reach: .own)
            weigh(first)
            apply(first.programs)
            settle()
            listen()
            // A load takes two looks. The second one comes at once, the clock takes over from there.
            context.after(0.7) { [weak self] in Task { await self?.refresh() } }
        } else {
            noticeExpiry?.release()
            query = ""
            selection = []
            cursor = nil
            anchor = nil
            notice = nil
            retry = nil
            isPointed = false
            // Nothing is held or computed while nobody is looking.
            if isLive { (programs, found, loads, hung, busy) = ([], [], [:], [], []) }
        }
    }

    /// Knows what runs for a moment without being on screen, or forgets it again.
    func lookOnce(_ isWanted: Bool) {
        guard isLive, !isOpen, isWanted == programs.isEmpty else { return }
        apply(isWanted ? Engine.look(Self.frontends(), excluding: Self.ownRoot, reach: .own).programs : [])
    }

    /// Watches for blocked programs, or stops watching once nothing is blocked.
    private func rearm() {
        guard isLive else { return }
        sentinel.watch(rules.map(\.target))
        if rules.isEmpty {
            guardDuty?.release()
            guardDuty = nil
        } else if guardDuty == nil {
            // The sentinel matches by path. This catches a blocked bundle that starts from somewhere else.
            let center = NSWorkspace.shared.notificationCenter
            let observer = center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let bundleID = app.bundleIdentifier else { return }
                let pid = app.processIdentifier
                MainActor.assumeIsolated { self?.judge(bundleID: bundleID, pid: pid) }
            }
            guardDuty = context.hold("Watches for blocked programs") { [weak self] in
                center.removeObserver(observer)
                self?.sentinel.watch([])
            }
        }
    }

    // MARK: Derived state

    /// Rows of the current tab. A search spans all tabs, so a name is found wherever it runs.
    var sections: [Section] {
        guard tab != .blocked, tab != .ended else { return [] }
        let needle = query.trimmingCharacters(in: .whitespaces)
        func section(_ title: String, _ kind: Program.Kind) -> Section {
            Section(title: title, programs: programs.filter {
                $0.kind == kind && (needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle)
                    || $0.id.localizedCaseInsensitiveContains(needle))
            })
        }
        let agents = section("Menu bar & agents", .agent), processes = section("Processes", .process)
        let all: [Section]
        switch (needle.isEmpty, tab) {
        case (true, .apps): all = [section("Apps", .app)]
        case (true, .background): all = [agents, processes]
        case (true, _): all = [section("System", .system)]
        case (false, _): all = [section("Apps", .app), agents, processes, section("System", .system)]
        }
        return all.filter { !$0.programs.isEmpty }
    }

    var visible: [Program] { sections.flatMap(\.programs) }

    var visibleRules: [BlockRule] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return rules.filter { needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle) }
    }

    var visibleEnded: [Ended] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return ended.filter { needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle) }
    }

    /// What an action applies to: the ticked rows, or the highlighted one while nothing is ticked.
    /// Always taken from what is on screen.
    var chosen: [Program] {
        visible.filter { selection.isEmpty ? $0.id == cursor : selection.contains($0.id) }
    }

    var canAct: Bool { !isBusy && !chosen.isEmpty }

    /// What the header says: the result of the last action, or where things stand.
    var banner: Notice {
        if let notice { return notice }
        if tab == .blocked {
            guard !rules.isEmpty else {
                return Notice(title: "Nothing is blocked.", detail: "Tick a program and press Block to keep it out.")
            }
            // Blocked and still there, because only root can end it: the lock is all that is missing.
            if !hasRoot, host.root != .unavailable, let rule = rules.first(where: { isRunning($0) && diagnoses[$0.id] == nil }) {
                return Notice(title: "\(rule.name) still runs.", detail: "Only root can stop it.", isWarning: true, offer: .unlock)
            }
            let title = rules.count == 1 ? "1 program stays out." : "\(rules.count) programs stay out."
            // Blocks end with the app: here is the one switch that makes them last.
            return host.launchesAtLogin ? Notice(title: title) : Notice(title: title, detail: "Blocks hold while Forcequitter runs.", offer: .launchAtLogin)
        }
        if tab == .ended {
            guard !ended.isEmpty else {
                return Notice(title: "Nothing waits to be started again.", detail: "What you force quit shows here until it runs again or the Mac restarts.")
            }
            return Notice(title: ended.count == 1 ? "1 program can be started again." : "\(ended.count) programs can be started again.",
                          detail: "Each one returns with the services that went with it.")
        }
        if host.root == .needsApproval {
            return Notice(title: greeting, detail: "Root access waits for your approval.", offer: .approve)
        }
        // Often there is a plain answer to the question.
        if let suspect {
            let id = suspect.program.id, isShown = cursor == id || selection == [id]
            // macOS brings back what is its own: ending that is not the answer.
            return Notice(title: greeting, detail: suspect.reason + (isShown && !suspect.program.isSystem ? " Press ↩ to quit it." : ""), offer: isShown ? nil : .show(id))
        }
        guard !hasActed else { return Notice(title: greeting) }
        guard !selection.isEmpty else { return Notice(title: greeting, detail: "Tick what should go, then quit or block it.") }
        let (them, keeps) = selection.count == 1 ? ("it", "keeps it") : ("them", "keeps them")
        return Notice(title: greeting, detail: "✕ quits \(them). ⊘ also \(keeps) out for good.")
    }

    /// Who most likely has to go: an app that does not answer, or else what has kept the
    /// processor busiest for a while.
    var suspect: (program: Program, reason: String)? {
        if let program = programs.first(where: { hung.contains($0.id) }) { return (program, "\(program.name) does not respond.") }
        func cores(_ program: Program) -> Double { loads[program.id]?.cores ?? 0 }
        guard let program = programs.filter({ busy.contains($0.id) && !$0.isProtected }).max(by: { cores($0) < cores($1) }) else { return nil }
        return (program, "\(program.name) keeps \(Self.cores(Int(cores(program).rounded()))) busy." + (program.isSystem ? " It is part of macOS." : ""))
    }

    private static func cores(_ count: Int) -> String {
        count > 1 ? "\(count) cores" : "a core"
    }

    /// What the header offers to do about what it says.
    var offer: Headline.Offer? {
        switch banner.offer {
        case .restart(let id)?:
            // Right after a force quit, the way back: with the services that went with the program.
            guard let entry = ended.first(where: { $0.id == id }) else { return nil }
            return Headline.Offer("Start again") { [weak self] in self?.startAgain([entry]) }
        case .show(let id)?:
            guard let program = programs.first(where: { $0.id == id }) else { return nil }
            return Headline.Offer("Show it") { [weak self] in self?.focus(program) }
        case .unlock?:
            let retry = retry
            return host.unlock { retry?() }
        case .launchAtLogin?: return Headline.Offer("Launch at login") { [host] in try? host.setLaunchesAtLogin(true) }
        case .uninstall(let id)?: return wayOut(id).map { Headline.Offer("Uninstall…", run: $0) }
        case .approve?: return Headline.Offer("Open System Settings") { RootAccess.openSettings() }
        case nil: return nil
        }
    }

    /// The way to uninstall a program, for an app somebody installed that is still there. Storage
    /// shows what would go with it before anything does. What protects itself takes its own uninstaller.
    func wayOut(_ id: Program.ID) -> (@MainActor () -> Void)? {
        guard Location.isInstalledApp(id), diagnoses[id] == nil, !isLive || FileManager.default.fileExists(atPath: id) else { return nil }
        return host.way(to: "storage", "apps" + id)
    }

    func reveal(_ id: Program.ID) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: id)])
    }

    func isRunning(_ rule: BlockRule) -> Bool {
        programs.contains { $0.id == rule.id }
    }

    /// How the user wants the list to be sorted.
    private static var usualOrder: Order { UserDefaults.standard.string(forKey: "processOrder").flatMap(Order.init) ?? .name }

    func sort(by order: Order, isKept: Bool = true) {
        guard order != self.order else { return }
        self.order = order
        if isLive, isKept { UserDefaults.standard.set(order.rawValue, forKey: "processOrder") }
        isUnsorted = true
        programs = arranged(found)
    }

    /// "load/Applications/Xcode.app": the list sorted by that, for this once, and the program
    /// under the highlight.
    public func visit(_ place: String) {
        let parts = place.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        if let order = parts.first.flatMap(Order.init) { sort(by: order, isKept: false) } else { turn(to: place) }
        if parts.count == 2, let program = programs.first(where: { $0.id == "/" + parts[1] }) { focus(program) }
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

    /// Puts the keyboard highlight on a program, in the list it belongs to.
    func focus(_ program: Program) {
        query = ""
        tab = switch program.kind {
        case .app: .apps
        case .agent, .process: .background
        case .system: .system
        }
        cursor = program.id
    }

    // MARK: Actions

    /// Force quits programs, or blocks them for good.
    /// - Parameter programs: Which. Without any, those that are chosen on screen.
    func terminate(_ verdict: Verdict, _ programs: [Program]? = nil) {
        guard !isBusy else { return }
        var victims = (programs ?? chosen).filter { !$0.isProtected }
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
        host.reveal()
    }

    func unblock(_ rule: BlockRule) {
        rules.removeAll { $0.id == rule.id }
        save()
        rearm()
        let system = rule.services.filter { $0.domain == Launchd.systemDomain }
        let session = rule.services.filter { $0.domain != Launchd.systemDomain }
        let escalate = hasRoot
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

    /// Starts programs again that were force quit, one after the other: loads the jobs that were
    /// unloaded with each, services before its interface, and opens the app if no job of its own
    /// brings it up.
    func startAgain(_ entries: [Ended]) {
        let entries = entries.filter { entry in ended.contains { $0.id == entry.id } }
        guard !isBusy, !entries.isEmpty else { return }
        isBusy = true
        notice = nil
        let escalate = hasRoot
        Task {
            var missing = 0
            for entry in entries {
                if entries.count > 1 { notice = Notice(title: "Starting \(entry.name).") }
                let bringsItselfUp = entry.order.last.map { $0.service.domain != Launchd.systemDomain && $0.program?.hasPrefix(entry.target.path + "/Contents/MacOS/") == true } ?? false
                let refused = await Engine.run { Engine.reload(entry, escalate: escalate) }
                var isUp = await Engine.run { Engine.isRunning(entry.target, waiting: bringsItselfUp) }
                if !isUp, entry.isApp { isUp = await Self.open(entry.target.path) }
                if !finish(entry, refused, isUp: isUp) { missing += 1 }
            }
            isBusy = false
            if entries.count > 1 {
                show(missing == 0 ? Notice(title: "\(entries.count) programs are back.")
                    : Notice(title: "\(entries.count - missing) of \(entries.count) programs are back.", detail: "The rows below say what is missing.", isWarning: true))
            }
            await refresh()
        }
    }

    /// Opens an app the way the Finder does. False if macOS could not start it.
    private static func open(_ path: String) async -> Bool {
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration()) { app, _ in
                continuation.resume(returning: app != nil)
            }
        }
    }

    /// Says how a start went, by the name of every job that stayed out, and takes the program
    /// off the list once all of it is back.
    /// - Returns: Whether it is.
    @discardableResult
    func finish(_ entry: Ended, _ refused: [Refusal], isUp: Bool) -> Bool {
        let loaded = entry.jobs.count - refused.count
        if refused.isEmpty, isUp || !entry.isApp {
            forget(entry.id)
            host.acknowledge()
            let services = loaded == 0 ? nil : loaded == 1 ? "1 service was loaded first." : "\(loaded) services were loaded first."
            show(Notice(title: "\(entry.name) is back.", detail: services))
            return true
        }
        failures[entry.id] = refused
        guard let first = refused.first else {
            show(Notice(title: "\(entry.name) did not open.", detail: loaded == 0 ? nil : "Its services are loaded. Open it from the Finder.", isWarning: true))
            return false
        }
        let title = refused.count == 1 ? "\(entry.name) is back without 1 service." : "\(entry.name) is back without \(refused.count) services."
        // Where only root access was missing, the lock is offered instead of the name of a job.
        if host.root != .unavailable, refused.allSatisfy({ $0.reason == .privilege }) {
            show(Notice(title: title, detail: refused.count == 1 ? "It belongs to the whole Mac." : "They belong to the whole Mac.", isWarning: true, offer: .unlock)) { [weak self] in
                self?.startAgain([entry])
            }
        } else {
            let more = refused.count == 1 ? "" : refused.count == 2 ? " So did 1 more." : " So did \(refused.count - 1) more."
            show(Notice(title: title, detail: "\(first.label) \(first.explanation)." + more, isWarning: true))
        }
        return false
    }

    /// Notes a program that was force quit, with the jobs that were unloaded on the way.
    func remember(_ program: Program, _ outcome: Outcome) {
        let jobs = outcome.unloaded ?? outcome.services.map { Unloaded(service: $0, file: nil, digest: nil, program: nil) }
        let isApp = Location.isBundle(program.id) && (program.kind == .app || program.kind == .agent)
        // Worth a note is what can be brought back: an app that can be opened, or anything that had a job.
        guard outcome.killed > 0 || !jobs.isEmpty, !program.isSystem, isApp || !jobs.isEmpty else { return }
        let entry = Ended(target: program.target, name: program.name, isApp: isApp, processes: outcome.killed, jobs: jobs)
        if let index = ended.firstIndex(where: { $0.id == entry.id }) {
            // Quit a second time, after it was opened by hand: what went the first time is still out.
            var merged = ended.remove(at: index)
            merged.merge(entry)
            ended.insert(merged, at: 0)
        } else {
            ended.insert(entry, at: 0)
        }
        failures[entry.id] = nil
        saveEnded()
    }

    private func forget(_ id: Ended.ID) {
        ended.removeAll { $0.id == id }
        failures[id] = nil
        saveEnded()
    }

    /// Takes off the list what runs again with all its jobs loaded, however it came back.
    private func settle() {
        let running = ended.filter { entry in programs.contains { $0.id == entry.id } || !entry.isApp }
        guard !running.isEmpty else { return }
        Task {
            for entry in running where await Engine.run({ Engine.isBack(entry) }) { forget(entry.id) }
        }
    }

    private func saveEnded() {
        try? endings.save(ended)
    }

    // MARK: Internals

    private func run(_ victims: [(program: Program, bundleID: String?)], _ verdict: Verdict) {
        isBusy = true
        selection = []
        cursor = nil
        let escalate = hasRoot
        Task {
            var results: [Report] = []
            for (program, bundleID) in victims {
                let target = program.target
                let outcome = await Engine.run { Engine.terminate(target, verdict, escalate: escalate) }
                results.append(Report(program: program, outcome: outcome))
                record(outcome, for: program.id)
                if verdict == .quit { remember(program, outcome) }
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
                rearm()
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
            host.acknowledge()
            let resisting = Set(results.filter { $0.outcome.remaining > 0 && $0.outcome.obstacle == .privilege }.map(\.program.id))
            show(Self.notice(for: results, verdict, root: host.root), retry: again(victims.filter { resisting.contains($0.program.id) }, verdict))
        }
    }

    /// The same action once more, for those that only lacked root access.
    private func again(_ victims: [(program: Program, bundleID: String?)], _ verdict: Verdict) -> @MainActor () -> Void {
        { [weak self] in self?.run(victims, verdict) }
    }

    /// Ends a blocked program that showed up again and counts the attempt.
    private func strike(_ target: Target, rule id: String) {
        // A program that is known to be shielded is left alone: another signal changes nothing.
        guard rules.contains(where: { $0.id == id }), diagnoses[id] == nil else { return }
        // A program that restarts itself raises a burst of matches. One strike at a time deals with
        // them; whatever arrives while it runs is covered by one more pass afterwards.
        guard strikes[id] == nil else { return strikes[id] = true }
        strikes[id] = false
        let escalate = hasRoot
        Task {
            let outcome = await Engine.run { Engine.terminate(target, .block, escalate: escalate) }
            if strikes.removeValue(forKey: id) == true { strike(target, rule: id) }
            // The rule may have been lifted while the kill was running.
            guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
            record(outcome, for: id)
            let name = rules[index].name
            rules[index].services += outcome.services.filter { !rules[index].services.contains($0) }
            if outcome.remaining == 0 {
                rules[index].strikes += 1
                host.flash()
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
              let path = Executable.path(of: pid), !rule.target.contains(path) else { return }
        strike(Target(path: Location.root(of: path)), rule: rule.id)
    }

    private func refresh() async {
        let own = Self.ownRoot, reach = hasRoot ? Engine.Reach.all : .time
        let fresh = await Engine.run { Engine.look(Self.frontends(), excluding: own, reach: reach) }
        guard isOpen else { return }
        weigh(fresh)
        apply(fresh.programs)
        listen()
    }

    /// Works out what the programs take of the Mac, and who has been at it for a while.
    private func weigh(_ look: Look) {
        let loads = meter.loads(of: look.programs, from: look.usages, at: look.at)
        if loads != self.loads { self.loads = loads }
        let busy = strains.note(strained)
        if busy != self.busy { self.busy = busy }
    }

    /// Programs that take more than half a core at this moment.
    private var strained: Set<Program.ID> {
        Set(loads.lazy.filter { ($0.value.cores ?? 0) >= 0.6 }.map(\.key))
    }

    /// Asks the apps with a Dock icon whether they still answer. One round at a time, because an
    /// app that hangs takes its time; it is only named once it let two in a row lapse.
    private func listen() {
        guard !isListening else { return }
        isListening = true
        Task { [weak self] in
            let silent = await background {
                Hang.silent(among: NSWorkspace.shared.runningApplications
                    .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }.map(\.processIdentifier))
            }
            guard let self else { return }
            isListening = false
            guard isOpen else { return }
            // What was frozen on purpose does not answer either.
            let hung = lapses.note(programs.lazy.filter { program in !program.isFrozen && program.processes.contains { silent.contains($0.pid) } }.map(\.id))
            if hung != self.hung { self.hung = hung }
        }
    }

    /// The programs in the order that was asked for. Rows keep their places while the pointer is
    /// over them or some are picked: where programs are ended, nothing slides under a click.
    private func arranged(_ fresh: [Program]) -> [Program] {
        guard order != .name else { return fresh }
        let isHeld = isPointed || !selection.isEmpty || cursor != nil
        guard isUnsorted || !isHeld else {
            let places = Dictionary(uniqueKeysWithValues: programs.enumerated().map { ($0.element.id, $0.offset) })
            return fresh.enumerated().sorted { (places[$0.element.id] ?? .max, $0.offset) < (places[$1.element.id] ?? .max, $1.offset) }.map(\.element)
        }
        func share(_ program: Program) -> Double {
            let load = loads[program.id]
            return (order == .load ? load?.cores : load?.memory.map { Double($0) }) ?? -1
        }
        // Loads are not known before the second look.
        isUnsorted = order == .load && loads.values.allSatisfy { $0.cores == nil }
        return fresh.enumerated().sorted { (share($0.element), $1.offset) > (share($1.element), $0.offset) }.map(\.element)
    }

    private func apply(_ fresh: [Program]) {
        found = fresh
        let fresh = arranged(fresh)
        // Publishing an identical list would redraw every row for nothing.
        guard fresh != programs else { return }
        programs = fresh
        let alive = Set(fresh.map(\.id))
        selection.formIntersection(alive)
        if let cursor, !alive.contains(cursor) { self.cursor = nil }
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

    /// - Parameter retry: What is done once more if the message offers to unlock root access for it.
    private func show(_ notice: Notice, retry: (@MainActor () -> Void)? = nil) {
        self.notice = notice
        self.retry = retry
        noticeExpiry?.release()
        noticeExpiry = context.after(notice.isWarning ? 8 : 5) { [weak self] in
            self?.notice = nil
            self?.retry = nil
        }
    }

    /// Asks macOS about every app one by one, so off the main thread where it can wait.
    nonisolated static func frontends() -> [pid_t: Frontend] {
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
        program.own.sorted { $0.path.count < $1.path.count }.lazy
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
                return Notice(title: "\(program.name) stays out.", detail: "It gets stopped whenever it tries to start.", offer: .uninstall(program.id))
            }
            if program.isSystem {
                return Notice(title: "\(program.name) was force quit.", detail: "macOS restarts it if it is needed.")
            }
            return Notice(title: "\(program.name) is gone.", offer: .restart(program.id))
        }
        // What root access would get done is offered along with the lock.
        let offer: Notice.Offer? = root != .unavailable && stubborn.contains { $0.outcome.obstacle == .privilege } ? .unlock : nil
        guard stubborn.count == 1 else {
            let isSame = stubborn.allSatisfy { $0.outcome.obstacle == first.outcome.obstacle && $0.outcome.guardian == first.outcome.guardian }
            return Notice(title: "\(stubborn.count) programs resist.", detail: isSame ? reason(first.outcome, root: root, plural: true) : "Each for a reason of its own.",
                          isWarning: true, offer: offer)
        }
        let name = first.program.name, outcome = first.outcome
        if first.lostFrontend {
            let count = outcome.remaining == 1 ? "1 process remains" : "\(outcome.remaining) processes remain"
            return Notice(title: "\(name) left the menu bar.",
                          detail: "\(count) in the background. " + reason(outcome, root: root, plural: outcome.remaining > 1), isWarning: true, offer: offer)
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
        return Notice(title: title, detail: detail, isWarning: true, offer: offer)
    }

    /// Why a program is still there, in a sentence.
    private static func reason(_ outcome: Outcome, root: RootAccess.State, plural: Bool) -> String {
        let (it, run, them) = plural ? ("They", "run", "them") : ("It", "runs", "it")
        switch outcome.obstacle {
        case .shielded?:
            guard let guardian = outcome.guardian else { return "A security extension vetoes the kill." }
            return guardian == Guardian.system ? "macOS does not let anyone end \(them)." : "\(guardian) vetoes the kill."
        case .systemExtension?:
            return "macOS runs \(them). Switch \(them) off under Login Items & Extensions."
        case .unreachable?:
            return "The root helper did not answer. Turn root access off and on again."
        case .privilege?:
            return root == .unavailable ? "\(it) \(run) as root, and this build has no root access." : "\(it) \(run) as root."
        case .revived?, nil:
            return "Something keeps restarting \(them)."
        }
    }
}
