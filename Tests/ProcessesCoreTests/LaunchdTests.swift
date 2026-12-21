import Foundation
import Testing
import TestSupport
@testable import ProcessesCore

/// Exercises launchd for real with a throwaway job in the caller's login session.
/// Opt-in, because it loads and unloads a job on the machine: `make test-system`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FORCEQUITTER_SYSTEM_TESTS"] != nil))
struct LaunchdTests {
    private let service = LaunchdService(domain: Launchd.domain, label: "ch.jexnator.forcequitter.fixture")

    /// Loads a KeepAlive job running the fixture, which shrugs off the SIGTERM launchd sends on unload.
    /// - Parameter inBundle: Keeps the job's file inside the bundle, where apps keep the jobs they register themselves.
    private func load(_ fixture: Fixture, inBundle: Bool = false) throws {
        let folder = inBundle ? fixture.bundle + "/Contents/Library/LaunchAgents" : (fixture.bundle as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let plist = folder + "/\(service.label).plist"
        let job: [String: Any] = ["Label": service.label, "ProgramArguments": [fixture.executable, "stubborn"],
                                  "KeepAlive": true, "RunAtLoad": true]
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: URL(fileURLWithPath: plist))
        try launchctl("bootstrap", service.domain, plist)
        // launchd starts jobs through xpcproxy; wait until that has turned into the fixture itself.
        #expect(eventually { !fixture.running.isEmpty && Launchd.running().values.contains(service) })
    }

    @discardableResult
    private func launchctl(_ arguments: String...) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return output
    }

    private func isLoaded() throws -> Bool { try launchctl("list").contains(service.label) }
    private func isDisabled() throws -> Bool {
        try launchctl("print-disabled", service.domain).contains("\"\(service.label)\" => disabled")
    }

    private func cleanUp(_ fixture: Fixture) {
        _ = try? launchctl("bootout", service.domain + "/" + service.label)
        _ = try? launchctl("enable", service.domain + "/" + service.label)
        fixture.remove()
    }

    @Test func quitUnloadsTheJobSoLaunchdCannotRestartIt() throws {
        let fixture = try Fixture()
        defer { cleanUp(fixture) }
        try load(fixture)

        let outcome = Terminator.run(fixture.target, .quit)

        #expect(outcome.services == [service])
        #expect(outcome.remaining == 0)
        #expect(eventually { (try? isLoaded()) == false })
        #expect(try !isDisabled())
    }

    @Test func killAloneLeavesTheJobToLaunchd() throws {
        let fixture = try Fixture()
        defer { cleanUp(fixture) }
        try load(fixture)

        let outcome = Terminator.run(fixture.target, .kill)

        #expect(outcome.services.isEmpty)
        #expect(try isLoaded())
    }

    @Test func blockDisablesTheJobAndRestoreBringsItBack() throws {
        let fixture = try Fixture()
        defer { cleanUp(fixture) }
        try load(fixture)

        let outcome = Terminator.run(fixture.target, .block)
        #expect(outcome.services == [service])
        #expect(outcome.remaining == 0)
        #expect(try isDisabled())
        #expect(eventually { (try? isLoaded()) == false })

        Launchd.restore(service)
        #expect(try !isDisabled())
    }

    @Test func whatWasQuitIsLoadedAgainFromTheFileItHadAndFromNoOther() throws {
        let fixture = try Fixture()
        defer { cleanUp(fixture) }
        try load(fixture, inBundle: true)

        // Quitting takes down what it takes to load the job again, while launchd still has it.
        let outcome = Terminator.run(fixture.target, .quit)
        let note = try #require(outcome.unloaded?.first)
        #expect(outcome.unloaded?.count == 1 && note.service == service && note.program == fixture.executable && note.digest?.count == 64)
        #expect(note.file == fixture.bundle + "/Contents/Library/LaunchAgents/\(service.label).plist")
        #expect(eventually { !Launchd.isLoaded(service) })

        // From that very file the job loads and runs as before; loading what is loaded is no error.
        #expect(Launchd.load(note, bundle: fixture.bundle) == nil && Launchd.isLoaded(service))
        #expect(eventually { !fixture.running.isEmpty })
        #expect(Launchd.load(note, bundle: fixture.bundle) == nil)

        _ = Terminator.run(fixture.target, .quit)
        #expect(eventually { !Launchd.isLoaded(service) })
        // Not from a place launchd reads no jobs from, which this file is in without its bundle named,
        #expect(Launchd.load(note) == .unsafe && !Launchd.isLoaded(service))
        // and not once the file was changed.
        let file = try #require(note.file)
        try (String(contentsOfFile: file, encoding: .utf8) + "\n").write(toFile: file, atomically: true, encoding: .utf8)
        #expect(Launchd.load(note, bundle: fixture.bundle) == .changed && !Launchd.isLoaded(service))
    }
}
