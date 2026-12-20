import AppKit
import Foundation
import Testing
import TestSupport
@testable import Forcequitter
import DesignKit
import ModuleKit
@testable import ProcessesCore

/// Drives the model the way the panel does, against real processes. The block list lives in a
/// temporary file, so the user's own list is never touched.
@MainActor
@Suite(.serialized)
struct AppModelTests {
    private let file = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)/blocklist.json")

    private func liveModel() -> AppModel {
        AppModel(blocklist: Blocklist(file: file))
    }

    private func settled(_ model: AppModel, within seconds: Double = 5, _ condition: () -> Bool = { true }) async -> Bool {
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
        model.panelDidOpen()
        defer { model.panelDidClose() }

        let listed = try #require(model.programs.first { $0.id == fixture.bundle })
        #expect(listed.kind == .process)
        #expect(listed.name == "Fixture")
        #expect(model.programs.allSatisfy { $0.id != Location.root(of: ProcessTable.path(of: getpid()) ?? "") })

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
        let model = liveModel()
        model.start()
        model.panelDidOpen()
        defer { model.panelDidClose() }

        model.tab = .background
        model.toggle(try #require(model.visible.first { $0.id == fixture.bundle }))
        model.terminate(.block)
        #expect(await settled(model) { model.rules.count == 1 })
        #expect(model.notice?.title == "Fixture stays out.")
        #expect(fixture.running.isEmpty)
        #expect(Blocklist(file: file).load().map(\.id) == [fixture.bundle])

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
        let guest = try fixture.launch()
        try await Task.sleep(for: .milliseconds(400))
        #expect(guest.isRunning)
    }

    @Test func whatTheSessionNeedsCannotBeTickedAndMacOSCannotBeBlocked() {
        let launchd = program("launchd", "/sbin/launchd", .system)
        let dock = program("Dock", "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", .system)
        let model = AppModel(fixture: .init(programs: [dock, launchd], tab: .system))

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
        let model = AppModel(fixture: .init(programs: [
            program("Sync", "/Applications/Sync.app/Contents/MacOS/Sync", .app),
            program("Notes", "/Applications/Notes.app/Contents/MacOS/Notes", .app),
            program("Cloud Sync", "/Applications/Cloud Sync.app/Contents/MacOS/Cloud Sync", .agent),
            program("daemon", "/Library/Sync Tools/daemon", .process),
            program("syncdefaultsd", "/usr/libexec/syncdefaultsd", .system),
        ]))
        #expect(model.sections.map(\.title) == [nil])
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
        let model = AppModel(fixture: .init(programs: apps + [agent, launchd]))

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
        let model = AppModel(fixture: .init(programs: apps))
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
        func notice(_ outcome: Outcome, _ verdict: Verdict = .quit, root: RootAccess.State = .on, lostFrontend: Bool = false) -> AppModel.Notice {
            AppModel.notice(for: [.init(program: agent, outcome: outcome, lostFrontend: lostFrontend)], verdict, root: root)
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

        #expect(notice(outcome(.privilege), root: .off).detail == "It runs as root. Unlock root access at the top right.")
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
        #expect(partial.detail == "2 processes remain in the background. They run as root. Unlock root access at the top right.")
    }

    @Test func aShieldedProgramIsMarkedInBothLists() {
        let agent = program("Shield Agent", "/Library/Shield/Shield Agent.app/Contents/MacOS/Shield Agent", .agent)
        let extensionProcess = program("com.shield.filter", "/Library/SystemExtensions/0B3F/com.shield.filter.systemextension/Contents/MacOS/com.shield.filter", .process)
        let rule = BlockRule(target: agent.target, name: agent.name, bundleID: nil)
        let shield = AppModel.Diagnosis(obstacle: .shielded, guardian: "Shield Corp")
        let model = AppModel(fixture: .init(programs: [agent, extensionProcess], rules: [rule], diagnoses: [agent.id: shield], tab: .background))

        #expect(model.diagnoses[agent.id]?.label == "Protected by Shield Corp")
        #expect(model.diagnoses[agent.id]?.explanation.contains("Only its own uninstaller") == true)
        #expect(extensionProcess.isSystemExtension && !agent.isSystemExtension)
        #expect(AppModel.Diagnosis(obstacle: .systemExtension, guardian: nil).label == "System extension, off only in System Settings")
        #expect(AppModel.Diagnosis(obstacle: .shielded, guardian: nil).label == "Protected")
    }

    @Test func theHeadlineExplainsEachState() {
        let empty = AppModel(fixture: .init(tab: .blocked))
        #expect(empty.headline.title == "Nothing is blocked.")
        let rule = BlockRule(target: Target(path: "/Applications/Foo.app"), name: "Foo", bundleID: nil)
        let blocked = AppModel(fixture: .init(rules: [rule], tab: .blocked))
        #expect(blocked.headline.title == "1 program stays out.")
        #expect(blocked.headline.detail?.contains("Launch at Login") == true)
        let idle = AppModel(fixture: .init(userName: "Ada"))
        #expect(idle.headline.title == "Who has to go, Ada?")
        let waiting = AppModel(fixture: .init(root: .needsApproval))
        #expect(waiting.headline.detail?.contains("System Settings") == true)
    }

    @Test func thePanelRendersLiveDataInBothAppearances() throws {
        let model = liveModel()
        model.panelDidOpen()
        defer { model.panelDidClose() }
        #expect(model.programs.contains { $0.kind == .app })
        #expect(model.programs.contains { $0.kind == .system })
        for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            let bitmap = try #require(Preview.render(PanelView(model: model), size: Theme.panelSize, appearance: appearance))
            // The canvas colour in the middle of the top edge proves the view was drawn, not a blank bitmap.
            let canvas = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 6))
            #expect(canvas.alphaComponent > 0.99)
            #expect(appearance == .darkAqua ? canvas.brightnessComponent < 0.2 : canvas.brightnessComponent > 0.9)
            // Opt-in export for a look at the real thing; never written by default, it shows what runs on this Mac.
            if let directory = ProcessInfo.processInfo.environment["FORCEQUITTER_RENDER_DIR"] {
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appending(path: "live-\(name).png"))
            }
        }
    }
}
