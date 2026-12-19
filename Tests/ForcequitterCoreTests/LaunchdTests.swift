import Foundation
import Testing
import TestSupport
@testable import ForcequitterCore

/// Exercises launchd for real with a throwaway job in the caller's login session.
/// Opt-in, because it loads and unloads a job on the machine: `make test-system`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FORCEQUITTER_SYSTEM_TESTS"] != nil))
struct LaunchdTests {
    private let service = LaunchdService(domain: Launchd.domain, label: "ch.jexnator.forcequitter.fixture")

    /// Loads a KeepAlive job running the fixture, which shrugs off the SIGTERM launchd sends on unload.
    private func load(_ fixture: Fixture) throws {
        let plist = (fixture.bundle as NSString).deletingLastPathComponent + "/\(service.label).plist"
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
}
