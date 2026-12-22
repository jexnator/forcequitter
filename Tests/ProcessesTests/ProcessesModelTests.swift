import ForcequitterKit
import Foundation
import Testing
import TestSupport
@testable import ModuleKit
@testable import Processes
@testable import ProcessesCore

/// Drives the model the way the panel does, against real processes. The block list lives in a
/// temporary file, so the user's own list is never touched.
@MainActor
@Suite(.serialized)
struct ProcessesModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var file: URL { directory.appending(path: "blocklist.json") }

    /// Root access is fixed to off, so no test ever reaches the real helper.
    private func context(root: RootAccess.State = .off) -> ModuleContext {
        ModuleContext(host: ModuleHost(root: root), directory: directory, pulse: Pulse())
    }

    private func liveModel(_ context: ModuleContext? = nil) -> ProcessesModel {
        ProcessesModel(context: context ?? self.context())
    }

    private func model(_ fixture: ProcessesModel.Fixture = .init(), root: RootAccess.State = .off) -> ProcessesModel {
        ProcessesModel(context: context(root: root), fixture: fixture)
    }

    private func settled(_ model: ProcessesModel, within seconds: Double = 5, _ condition: () -> Bool = { true }) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !model.isBusy, condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return !model.isBusy && condition()
    }

    private func program(_ name: String, _ path: String, _ kind: Program.Kind) -> Program {
        Program(id: Location.root(of: path), name: name, kind: kind,
                processes: [ProcessEntry(pid: 4_000_000, parent: 1, uid: getuid(), path: path)])
    }

    @Test func listsARunningProgramAndForceQuitsIt() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let process = try fixture.launch("parent")
        #expect(eventually { fixture.running.count == 2 })
        let model = liveModel()
        model.attention(true)
        defer { model.attention(false) }

        let listed = try #require(model.programs.first { $0.id == fixture.bundle })
        #expect(listed.kind == .process)
        #expect(listed.name == "Fixture")
        #expect(model.programs.allSatisfy { $0.id != Location.root(of: Executable.path(of: getpid()) ?? "") })

        // A tick only counts while its row is on screen.
        model.toggle(listed)
        #expect(!model.canAct)
        model.tab = .background
        #expect(model.selection.isEmpty && !model.canAct)
        model.toggle(listed)
        #expect(model.canAct)
        model.terminate(.quit)

        #expect(await settled(model) { model.notice != nil })
        #expect(model.notice?.title == "Fixture is gone.")
        #expect(model.notice?.isWarning == false)
        #expect(model.selection.isEmpty)
        #expect(model.programs.allSatisfy { $0.id != fixture.bundle })
        #expect(!process.isRunning)
        #expect(fixture.running.isEmpty)
        #expect(model.rules.isEmpty)
    }

    @Test func aBlockedProgramIsStoppedOnEveryStartUntilItIsUnblocked() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.launch()
        #expect(eventually { !fixture.running.isEmpty })
        let context = context()
        let model = liveModel(context)
        model.start()
        // With nothing blocked the module keeps nothing alive.
        #expect(context.notes.isEmpty)
        model.attention(true)
        defer { model.attention(false) }

        model.tab = .background
        model.toggle(try #require(model.visible.first { $0.id == fixture.bundle }))
        model.terminate(.block)
        #expect(await settled(model) { model.rules.count == 1 })
        #expect(model.notice?.title == "Fixture stays out.")
        #expect(fixture.running.isEmpty)
        #expect(Blocklist(file: file).load().map(\.id) == [fixture.bundle])
        #expect(context.notes == ["Watches for blocked programs"])

        // Every further start has to die without anyone touching the panel.
        for attempt in 1...2 {
            let intruder = try fixture.launch()
            #expect(await settled(model) { model.rules.first?.strikes == attempt })
            #expect(!intruder.isRunning)
        }
        #expect(Blocklist(file: file).load().first?.strikes == 2)

        model.unblock(try #require(model.rules.first))
        #expect(await settled(model) { model.notice?.title == "Fixture may run again." })
        #expect(model.rules.isEmpty)
        #expect(Blocklist(file: file).load().isEmpty)
        #expect(context.notes.isEmpty)
        let guest = try fixture.launch()
        try await Task.sleep(for: .milliseconds(400))
        #expect(guest.isRunning)
    }

    @Test func whatTheSessionNeedsCannotBeTickedAndMacOSCannotBeBlocked() {
        let launchd = program("launchd", "/sbin/launchd", .system)
        let dock = program("Dock", "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", .system)
        let model = model(.init(programs: [dock, launchd], tab: .system))

        model.toggle(launchd)
        #expect(model.selection.isEmpty)
        #expect(model.notice?.isWarning == true)

        model.toggle(dock)
        #expect(model.selection == [dock.id])
        model.terminate(.block)
        #expect(model.notice?.title == "macOS itself cannot be blocked.")
        #expect(model.rules.isEmpty)
        #expect(!model.isBusy)
    }

    @Test func aSearchSpansEveryTabAndTheKeyboardWalksTheResults() {
        let model = model(.init(programs: [
            program("Sync", "/Applications/Sync.app/Contents/MacOS/Sync", .app),
            program("Notes", "/Applications/Notes.app/Contents/MacOS/Notes", .app),
            program("Cloud Sync", "/Applications/Cloud Sync.app/Contents/MacOS/Cloud Sync", .agent),
            program("daemon", "/Library/Sync Tools/daemon", .process),
            program("syncdefaultsd", "/usr/libexec/syncdefaultsd", .system),
        ]))
        #expect(model.sections.map(\.title) == ["Apps"])
        #expect(model.visible.map(\.name) == ["Sync", "Notes"])

        model.query = "sync"
        #expect(model.sections.map(\.title) == ["Apps", "Menu bar & agents", "Processes", "System"])
        #expect(model.visible.map(\.name) == ["Sync", "Cloud Sync", "daemon", "syncdefaultsd"])
        #expect(model.cursor == model.visible.first?.id)
        #expect(model.chosen.map(\.name) == ["Sync"])

        model.moveCursor(by: 1)
        model.moveCursor(by: 1)
        #expect(model.chosen.map(\.name) == ["daemon"])
        model.moveCursor(by: 10)
        #expect(model.chosen.map(\.name) == ["syncdefaultsd"])
        model.moveCursor(by: -10)
        #expect(model.chosen.map(\.name) == ["Sync"])

        #expect(model.clearInput())
        #expect(model.query.isEmpty && model.cursor == nil)
        #expect(!model.clearInput())
    }

    @Test func shiftSelectsARangeAndSelectAllTicksWhatIsOnScreen() {
        let launchd = program("launchd", "/sbin/launchd", .system)
        let names = ["Alpha", "Bravo", "Charlie", "Delta", "Echo"]
        let apps = names.map { program($0, "/Applications/\($0).app/Contents/MacOS/\($0)", .app) }
        let agent = program("Echo Agent", "/Applications/Echo Agent.app/Contents/MacOS/Echo Agent", .agent)
        let model = model(.init(programs: apps + [agent, launchd]))

        model.toggle(apps[1])
        model.toggle(apps[3], extending: true)
        #expect(model.selection == Set(apps[1...3].map(\.id)))
        // The range grows from the last plain click, in either direction, and never unticks.
        model.toggle(apps[0], extending: true)
        #expect(model.selection == Set(apps[0...3].map(\.id)))
        // Without a starting point, shift behaves like a plain click.
        #expect(model.clearInput())
        model.toggle(apps[4], extending: true)
        #expect(model.selection == [apps[4].id])

        model.selectAll()
        #expect(model.selection == Set(apps.map(\.id)))
        #expect(model.chosen.count == 5)

        // A search spans every tab; select all then means all results, and a narrower search drops the rest.
        model.query = "echo"
        #expect(model.selection == [apps[4].id])
        model.selectAll()
        #expect(model.selection == [apps[4].id, agent.id])
        model.query = "echo agent"
        #expect(model.selection == [agent.id])

        // What the session needs is never part of a range or of "all".
        model.tab = .system
        model.query = ""
        model.selectAll()
        #expect(model.selection.isEmpty)
    }

    @Test func shiftAndArrowsTickRowsAlongTheWay() {
        let apps = ["Alpha", "Bravo", "Charlie"].map { program($0, "/Applications/\($0).app/Contents/MacOS/\($0)", .app) }
        let model = model(.init(programs: apps))
        model.moveCursor(by: 1)
        #expect(model.selection.isEmpty)
        model.moveCursor(by: 1, extending: true)
        model.moveCursor(by: 1, extending: true)
        #expect(model.selection == Set(apps.map(\.id)))
    }

    @Test func aFailedKillIsExplainedByItsCause() {
        let agent = program("Shield Agent", "/Library/Shield/Shield Agent.app/Contents/MacOS/Shield Agent", .agent)
        func outcome(_ obstacle: Obstacle?, guardian: String? = nil, services: [LaunchdService] = []) -> Outcome {
            var outcome = Outcome()
            outcome.remaining = 1
            outcome.obstacle = obstacle
            outcome.guardian = guardian
            outcome.services = services
            return outcome
        }
        func notice(_ outcome: Outcome, _ verdict: Verdict = .quit, root: RootAccess.State = .on, lostFrontend: Bool = false) -> ProcessesModel.Notice {
            ProcessesModel.notice(for: [.init(program: agent, outcome: outcome, lostFrontend: lostFrontend)], verdict, root: root)
        }
        let job = LaunchdService(domain: "gui/501", label: "com.shield.agent")

        let shielded = notice(outcome(.shielded, guardian: "Shield Corp"))
        #expect(shielded.title == "Shield Agent is protected.")
        #expect(shielded.detail == "Shield Corp vetoes the kill. Only its own uninstaller can stop it.")
        #expect(shielded.isWarning)
        // Blocking it still switched off its launchd job, and the message says what that is worth.
        #expect(notice(outcome(.shielded, guardian: "Shield Corp", services: [job]), .block).detail
            == "Shield Corp vetoes the kill. Its launch job is off from the next login.")
        #expect(notice(outcome(.shielded)).detail == "A security extension vetoes the kill. Only its own uninstaller can stop it.")
        #expect(notice(outcome(.shielded, guardian: Guardian.system)).detail == "macOS does not let anyone end it.")

        let sysext = notice(outcome(.systemExtension))
        #expect(sysext.title == "Shield Agent is a system extension.")
        #expect(sysext.detail == "macOS runs it. Switch it off under Login Items & Extensions.")

        #expect(notice(outcome(.privilege), root: .off).detail == "It runs as root.")
        #expect(notice(outcome(.privilege), root: .unavailable).detail == "It runs as root, and this build has no root access.")
        // A helper that stays silent is our problem, not a shield, and must not be reported as one.
        #expect(notice(outcome(.unreachable)).title == "Shield Agent resists.")
        #expect(notice(outcome(.unreachable)).detail == "The root helper did not answer. Turn root access off and on again.")
        #expect(notice(outcome(.revived)).detail == "Something keeps restarting it. Block it to keep it out.")
        #expect(notice(outcome(.revived), .block).detail == "Something keeps restarting it.")

        // The interface went, the rest stayed: both halves are reported.
        var rest = outcome(.privilege)
        rest.remaining = 2
        let partial = notice(rest, root: .off, lostFrontend: true)
        #expect(partial.title == "Shield Agent left the menu bar.")
        #expect(partial.detail == "2 processes remain in the background. They run as root." && partial.offer == .unlock)
    }

    @Test func anAppThatIsKeptOutCanBeUninstalledFromThere() throws {
        let huddle = program("Huddle", "/Applications/Huddle.app/Contents/MacOS/Huddle", .app), agent = program("Agent", "/Library/Agent/Agent.app/Contents/MacOS/Agent", .agent)
        let notice = ProcessesModel.notice(for: [.init(program: huddle, outcome: Outcome())], .block, root: .on)
        #expect(notice.title == "Huddle stays out." && notice.offer == .uninstall(huddle.id))
        var ways: [String] = []
        let context = context()
        context.host.onWay = { module, place in { ways.append("\(module.rawValue)/\(place)") } }
        let listed = ProcessesModel(context: context, fixture: .init(programs: [huddle, agent], notice: notice)), offer = try #require(listed.headline.offer)
        offer.run()
        #expect(offer.title == "Uninstall…" && ways == ["storage/apps/Applications/Huddle.app"])
        // Only an app somebody installed, only while it is there, and only with Storage switched on.
        #expect(listed.wayOut(agent.id) == nil && liveModel(context).wayOut("/Applications/Surely Not There.app") == nil)
        #expect(model(.init(programs: [huddle], notice: notice)).headline.offer == nil)
        // What protects itself is removed by its own uninstaller.
        let shield = ProcessesModel.Diagnosis(obstacle: .shielded, guardian: "Shield Corp")
        #expect(ProcessesModel(context: context, fixture: .init(programs: [huddle], diagnoses: [huddle.id: shield])).wayOut(huddle.id) == nil)
    }

    @Test func aShieldedProgramIsMarkedInBothLists() {
        let agent = program("Shield Agent", "/Library/Shield/Shield Agent.app/Contents/MacOS/Shield Agent", .agent)
        let extensionProcess = program("com.shield.filter", "/Library/SystemExtensions/0B3F/com.shield.filter.systemextension/Contents/MacOS/com.shield.filter", .process)
        let rule = BlockRule(target: agent.target, name: agent.name, bundleID: nil)
        let shield = ProcessesModel.Diagnosis(obstacle: .shielded, guardian: "Shield Corp")
        let model = model(.init(programs: [agent, extensionProcess], rules: [rule], diagnoses: [agent.id: shield], tab: .background))

        #expect(model.diagnoses[agent.id]?.label == "Protected by Shield Corp")
        #expect(model.diagnoses[agent.id]?.explanation.contains("Only its own uninstaller") == true)
        #expect(extensionProcess.isSystemExtension && !agent.isSystemExtension)
        #expect(ProcessesModel.Diagnosis(obstacle: .systemExtension, guardian: nil).label == "System extension, off only in System Settings")
        #expect(ProcessesModel.Diagnosis(obstacle: .shielded, guardian: nil).label == "Protected")
    }

    @Test func theHeadlineExplainsEachState() {
        let empty = model(.init(tab: .blocked))
        #expect(empty.headline.title == "Nothing is blocked.")
        let rule = BlockRule(target: Target(path: "/Applications/Foo.app"), name: "Foo", bundleID: nil)
        let blocked = model(.init(rules: [rule], tab: .blocked))
        #expect(blocked.headline.title == "1 program stays out.")
        // Blocks end with the app: the switch that makes them last is offered right there, and
        // pressing it is all it takes.
        #expect(blocked.headline.detail == "Blocks hold while Forcequitter runs." && blocked.headline.offer?.title == "Launch at login")
        blocked.headline.offer?.run()
        #expect(blocked.headline.offer == nil && blocked.headline.detail == nil)
        let idle = model(.init(userName: "Ada"))
        #expect(idle.headline.title == "Who has to go, Ada?")
        let waiting = model(root: .needsApproval)
        #expect(waiting.headline.detail == "Root access waits for your approval." && waiting.headline.offer?.title == "Open System Settings")
        // The result of an action can offer the way back, and a failure is marked as one.
        let foo = Ended(target: Target(path: "/Applications/Foo.app"), name: "Foo", isApp: true, processes: 1, jobs: [])
        let gone = model(.init(ended: [foo], notice: .init(title: "Foo is gone.", offer: .restart(foo.id))))
        #expect(gone.headline.offer?.title == "Start again" && !gone.headline.isAlert)
        // Nothing to start again with, no offer.
        #expect(model(.init(notice: .init(title: "Foo is gone.", offer: .restart(foo.id)))).headline.offer == nil)
        #expect(model(.init(notice: .init(title: "Foo resists.", isWarning: true))).headline.isAlert)
    }

    @Test func theGreetingNamesWhoMostLikelyHasToGo() throws {
        let names = ["Alpha", "Bravo", "Charlie"]
        let apps = names.map { program($0, "/Applications/\($0).app/Contents/MacOS/\($0)", .app) }
        let indexer = program("mds", "/System/Library/Frameworks/Metadata.framework/mds", .system)
        func greeting(_ fixture: ProcessesModel.Fixture) -> (model: ProcessesModel, headline: Headline) {
            let model = model(fixture)
            return (model, model.headline)
        }
        // Nobody stands out: how it works.
        #expect(greeting(.init(programs: apps, loads: [apps[0].id: Load(cores: 0.3, memory: 1)])).headline.offer == nil)

        // An app that hangs comes before one that is only busy.
        let hangs = greeting(.init(programs: apps, loads: [apps[2].id: Load(cores: 3, memory: 1)], hung: [apps[1].id]))
        #expect(hangs.headline.detail == "Bravo does not respond." && hangs.headline.offer?.title == "Show it")
        // The offer puts it under the highlight and ends nothing. From there it is one key.
        hangs.headline.offer?.run()
        #expect(hangs.model.cursor == apps[1].id && hangs.model.chosen == [apps[1]] && hangs.model.programs.count == 3)
        #expect(hangs.model.headline.detail == "Bravo does not respond. Press ↩ to quit it." && hangs.model.headline.offer == nil)

        // Of those that are busy the busiest is named, by the cores it keeps busy.
        let busy = greeting(.init(programs: apps, loads: [apps[0].id: Load(cores: 0.9, memory: 1), apps[2].id: Load(cores: 2.6, memory: 1)]))
        #expect(busy.headline.detail == "Charlie keeps 3 cores busy.")
        #expect(greeting(.init(programs: apps, loads: [apps[0].id: Load(cores: 0.7, memory: 1)])).headline.detail == "Alpha keeps a core busy.")

        // macOS brings its own back: it is named and shown, and ending it is not suggested.
        let system = greeting(.init(programs: apps + [indexer], loads: [indexer.id: Load(cores: 2, memory: nil)]))
        #expect(system.headline.detail == "mds keeps 2 cores busy. It is part of macOS.")
        system.headline.offer?.run()
        #expect(system.model.tab == .system && system.model.headline.detail == "mds keeps 2 cores busy. It is part of macOS." && system.model.headline.offer == nil)
        // What the session depends on is never a suspect.
        let window = program("WindowServer", "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", .system)
        #expect(window.isProtected && greeting(.init(programs: [window], loads: [window.id: Load(cores: 2, memory: nil)])).headline.offer == nil)
    }

    @Test func theListIsSortedByWhatIsAskedAndHoldsStillUnderTheHand() {
        let names = ["Alpha", "Bravo", "Charlie", "Delta"]
        let apps = names.map { program($0, "/Applications/\($0).app/Contents/MacOS/\($0)", .app) }
        let loads = [apps[0].id: Load(cores: 0.1, memory: 900), apps[1].id: Load(cores: 0.8, memory: 100), apps[3].id: Load(cores: nil, memory: 500)]
        let model = model(.init(programs: apps, loads: loads))
        #expect(model.visible.map(\.name) == names)
        // What is not known comes last, and among equals the name decides.
        model.sort(by: .load)
        #expect(model.visible.map(\.name) == ["Bravo", "Alpha", "Charlie", "Delta"])
        model.sort(by: .memory)
        #expect(model.visible.map(\.name) == ["Alpha", "Delta", "Bravo", "Charlie"])
        model.sort(by: .name)
        #expect(model.visible.map(\.name) == names)
        // With every list the choice starts from, the first look already obeys it.
        #expect(self.model(.init(programs: apps, loads: loads, order: .memory)).visible.first?.name == "Alpha")
    }

    @Test func aMessageThatMissesRootAccessOffersTheLockAndTriesAgain() {
        let agent = program("Agent", "/Library/Agent/Agent.app/Contents/MacOS/Agent", .agent)
        let resists = ProcessesModel.Notice(title: "Agent resists.", detail: "It runs as root.", isWarning: true, offer: .unlock)
        let locked = model(.init(programs: [agent], tab: .background, notice: resists))
        #expect(locked.headline.offer?.title == "Unlock root access")

        // A blocked program that still runs lacks nothing but root access. With it, or without a
        // way to get it, there is nothing to offer.
        let rule = BlockRule(target: agent.target, name: agent.name, bundleID: nil)
        let still = model(.init(programs: [agent], rules: [rule], tab: .blocked))
        #expect(still.headline == Headline(title: "Agent still runs.", detail: "Only root can stop it.", isAlert: true, offer: still.headline.offer))
        #expect(still.headline.offer?.title == "Unlock root access")
        #expect(model(.init(programs: [agent], rules: [rule], tab: .blocked), root: .on).headline.title == "1 program stays out.")
        #expect(model(.init(programs: [agent], rules: [rule], tab: .blocked), root: .unavailable).headline.title == "1 program stays out.")
        #expect(model(.init(rules: [rule], tab: .blocked)).headline.title == "1 program stays out.")

        // Several that resist for the same reason share a sentence, and for different ones they do not.
        func outcome(_ obstacle: Obstacle) -> Outcome {
            var outcome = Outcome()
            (outcome.remaining, outcome.obstacle) = (1, obstacle)
            return outcome
        }
        let same = ProcessesModel.notice(for: [.init(program: agent, outcome: outcome(.privilege)), .init(program: agent, outcome: outcome(.privilege))], .quit, root: .off)
        #expect(same.title == "2 programs resist." && same.detail == "They run as root." && same.offer == .unlock)
        let mixed = ProcessesModel.notice(for: [.init(program: agent, outcome: outcome(.revived)), .init(program: agent, outcome: outcome(.privilege))], .quit, root: .off)
        #expect(mixed.detail == "Each for a reason of its own." && mixed.offer == .unlock)
        #expect(ProcessesModel.notice(for: [.init(program: agent, outcome: outcome(.privilege))], .quit, root: .unavailable).offer == nil)
    }

    @Test func whatIsForceQuitIsNotedAndStartedAgainWithItsServices() throws {
        let app = program("Tunnel", "/Applications/Tunnel.app/Contents/MacOS/Tunnel", .agent)
        let tool = program("syncd", "/usr/local/bin/syncd", .process)
        let model = model(.init(programs: [app, tool]))
        func job(_ label: String, _ domain: String = "gui/501") -> Unloaded {
            Unloaded(service: LaunchdService(domain: domain, label: label), file: nil, digest: nil, program: nil)
        }
        var outcome = Outcome()
        outcome.killed = 3
        outcome.unloaded = [job("com.tunnel.ui"), job("com.tunnel.daemon", "system")]
        model.remember(app, outcome)
        #expect(model.ended.map(\.name) == ["Tunnel"] && model.ended[0].jobs.count == 2 && model.ended[0].isApp && model.ended[0].processes == 3)
        // A bare program without a job has nothing to be started again with. With one, it has.
        var bare = Outcome()
        bare.killed = 1
        model.remember(tool, bare)
        #expect(model.ended.count == 1)
        bare.unloaded = [job("com.vendor.syncd")]
        model.remember(tool, bare)
        #expect(model.ended.map(\.name) == ["syncd", "Tunnel"] && !model.ended[0].isApp)
        // Nothing went, nothing is noted, and what ships with macOS comes back by itself.
        model.remember(program("Idle", "/Applications/Idle.app/Contents/MacOS/Idle", .app), Outcome())
        model.remember(program("Finder", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", .system), outcome)
        #expect(model.ended.count == 2)
        // Quit once more after it was opened by hand: it moves to the top and keeps what went before.
        var second = Outcome()
        second.killed = 1
        model.remember(app, second)
        #expect(model.ended.map(\.name) == ["Tunnel", "syncd"] && model.ended[0].jobs.count == 2)
        // The list is kept for the next launch of the app.
        #expect(Endings(file: directory.appending(path: "ended.json")).load().map(\.name) == ["Tunnel", "syncd"])

        // It has a page of its own, a search, and a command in the palette for each.
        model.tab = .ended
        // Several of them can come back at once.
        #expect(model.actions.map(\.label) == ["Start all again"] && model.actions[0].count == 2)
        #expect(model.headline == Headline(title: "2 programs can be started again.", detail: "Each one returns with the services that went with it."))
        #expect(model.scopes.map(\.title).last == "Ended" && model.prompt == "Search ended" && model.visible.isEmpty && !model.canAct)
        #expect(model.commands(matching: "").map(\.title).prefix(2) == ["Start Tunnel again", "Start syncd again"])
        let again = try #require(model.commands(matching: "tunnel").first { $0.title == "Start Tunnel again" })
        #expect(again.detail == "3 processes, 2 services")
        model.query = "syn"
        #expect(model.visibleEnded.map(\.name) == ["syncd"])
        model.query = ""

        // How a start went is said by the name of every job that stayed out, and the program stays on the list.
        let tunnel = model.ended[0]
        model.finish(tunnel, [Refusal(label: "com.tunnel.daemon", reason: .unknown)], isUp: true)
        #expect(model.headline == Headline(title: "Tunnel is back without 1 service.", detail: "com.tunnel.daemon was not unloaded by Forcequitter since the Mac started.", isAlert: true))
        #expect(model.ended.count == 2 && model.failures[tunnel.id] == [Refusal(label: "com.tunnel.daemon", reason: .unknown)])
        model.finish(tunnel, [Refusal(label: "com.tunnel.daemon", reason: .privilege), Refusal(label: "com.tunnel.ui", reason: .changed)], isUp: false)
        #expect(model.headline == Headline(title: "Tunnel is back without 2 services.", detail: "com.tunnel.daemon needs root access. So did 1 more.", isAlert: true))
        // Its services are loaded and the app did not open: that is said, and it stays.
        model.finish(tunnel, [], isUp: false)
        #expect(model.headline == Headline(title: "Tunnel did not open.", detail: "Its services are loaded. Open it from the Finder.", isAlert: true) && model.ended.count == 2)
        // All of it back: it leaves the list.
        model.finish(tunnel, [], isUp: true)
        #expect(model.headline == Headline(title: "Tunnel is back.", detail: "2 services were loaded first.") && model.ended.map(\.name) == ["syncd"] && model.failures.isEmpty)
        // A program without an interface is back once its job is.
        model.finish(model.ended[0], [], isUp: false)
        #expect(model.headline == Headline(title: "syncd is back.", detail: "1 service was loaded first.") && model.ended.isEmpty)
        #expect(model.headline.title == "syncd is back." && Endings(file: directory.appending(path: "ended.json")).load().isEmpty)
        model.tab = .apps
        model.tab = .ended
        #expect(model.commands(matching: "").map(\.title).first == "Show apps")
    }

    @Test func theModuleSpeaksTheContractOfTheShell() throws {
        let apps = ["Alpha", "Bravo"].map { program($0, "/Applications/\($0).app/Contents/MacOS/\($0)", .app) }
        let model = model(.init(programs: apps))
        #expect(model.scopes.map(\.title) == ["Apps", "Background", "System", "Blocked", "Ended"])
        #expect(model.scope == "0" && model.prompt == "Search")

        // Nothing chosen: the buttons that end things are dead, the one that adds a rule is not.
        func action(_ role: Action.Role) -> Action? { model.actions.first { $0.role == role } }
        #expect(action(.primary)?.isEnabled == false && action(.secondary)?.isEnabled == false && action(.leading)?.isEnabled == true)

        #expect(model.handle(.down(extending: false)))
        #expect(model.chosen.map(\.name) == ["Alpha"])
        #expect(action(.primary)?.isEnabled == true && action(.primary)?.count == 0)
        #expect(model.handle(.selectAll))
        #expect(action(.primary)?.count == 2 && action(.secondary)?.isEnabled == true)

        // Escape peels off the selection and then has nothing left to do.
        #expect(model.handle(.escape) && model.selection.isEmpty)
        #expect(!model.handle(.escape))

        model.scope = "3"
        #expect(model.tab == .blocked && model.prompt == "Search blocked")
        // Lists without ticks have no use for quitting and blocking: only adding a rule stays, and
        // the list of what ended keeps its buttons in its rows.
        #expect(model.actions.map(\.id) == ["processes.add"])
        model.scope = "4"
        #expect(model.tab == .ended && model.actions.isEmpty)
        model.scope = "3"
        model.scope = "nonsense"
        #expect(model.tab == .blocked)
    }

    @Test func thePaletteLeadsToAProgramWithoutEndingIt() throws {
        let app = program("Echo", "/Applications/Echo.app/Contents/MacOS/Echo", .app)
        let agent = program("Echo Agent", "/Applications/Echo Agent.app/Contents/MacOS/Echo Agent", .agent)
        let system = program("echod", "/usr/libexec/echod", .system)
        let model = model(.init(programs: [app, agent, system], selection: [app.id]))

        // Without a query the palette lists the ways in, not every running program.
        #expect(model.commands(matching: "").map(\.title) == ["Show apps", "Show background programs", "Show system processes",
                                                              "Show blocked programs", "Show ended programs", "Block a program that is not running…"])
        let found = model.commands(matching: "ech")
        #expect(found.prefix(3).map(\.title) == ["Echo", "Echo Agent", "echod"])
        #expect(found.allSatisfy { $0.opensModule })

        // Running the hit puts the highlight on the program, in its own list. Nothing is ticked, nothing ends.
        try #require(found.first { $0.title == "Echo Agent" }).run()
        #expect(model.tab == .background && model.cursor == agent.id && model.selection.isEmpty)
        #expect(model.chosen.map(\.id) == [agent.id] && model.programs.count == 3)
        try #require(found.first { $0.title == "echod" }).run()
        #expect(model.tab == .system && model.cursor == system.id)

        try #require(model.commands(matching: "").first { $0.title == "Show blocked programs" }).run()
        #expect(model.tab == .blocked)

        // Whoever types the verb means it. What macOS needs is never offered for blocking.
        #expect(model.commands(matching: "quit ech").prefix(3).map(\.title) == ["Quit Echo", "Quit Echo Agent", "Quit echod"])
        #expect(model.commands(matching: "Kill echo").first?.detail == "Ends its process")
        #expect(model.commands(matching: "block ech").filter { $0.title.hasPrefix("Block Ech") }.map(\.title) == ["Block Echo", "Block Echo Agent"])
        #expect(!model.commands(matching: "block ech").contains { $0.title == "Block echod" })
    }

    @Test func aTypedVerbEndsAProgramWhileAnotherModuleIsOnScreen() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let process = try fixture.launch("parent")
        #expect(eventually { fixture.running.count == 2 })
        let model = liveModel()
        // What runs is looked up when something is typed, and forgotten when the palette closes.
        model.seek("")
        #expect(model.programs.isEmpty)
        model.seek("k")
        let order = try #require(model.commands(matching: "kill fixture").first { $0.id == "processes.quit.\(fixture.bundle)" })
        #expect(order.title == "Kill Fixture" && order.detail == "Ends its process" && order.opensModule)
        model.seek(nil)
        #expect(model.programs.isEmpty)

        order.run()
        #expect(await settled(model) { model.notice != nil })
        #expect(model.notice?.title == "Fixture is gone." && !process.isRunning && fixture.running.isEmpty)
    }
}
