import Foundation
import Testing
import TestSupport
@testable import ForcequitterCore

@Suite struct TerminatorTests {
    @Test func endsABundleWithEverythingItSpawned() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let process = try fixture.launch("parent")
        _ = eventually { fixture.running.count == 2 }
        // Spelled out, so a failure shows which process was missing or extra.
        #expect(fixture.running.map(\.path).sorted() == ["/bin/sleep", fixture.executable])

        let outcome = Terminator.run(fixture.target, .quit)

        #expect(outcome.killed == 2)
        #expect(outcome.remaining == 0)
        #expect(outcome.denied.isEmpty)
        process.waitUntilExit()
        #expect(process.terminationReason == .uncaughtSignal)
        #expect(process.terminationStatus == SIGKILL)
    }

    @Test func leavesOtherProgramsAlone() throws {
        let victim = try Fixture(), bystander = try Fixture()
        defer { victim.remove(); bystander.remove() }
        try victim.launch()
        let survivor = try bystander.launch()
        #expect(eventually { victim.running.count == 1 && bystander.running.count == 1 })

        #expect(Terminator.run(victim.target, .quit).remaining == 0)
        usleep(100_000)
        #expect(survivor.isRunning)
        #expect(bystander.running.count == 1)
    }

    @Test func survivesAProgramThatIgnoresPoliteSignals() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.launch("stubborn")
        #expect(eventually { !fixture.running.isEmpty })

        #expect(Terminator.run(fixture.target, .quit).remaining == 0)
    }

    @Test func doesNothingForAProgramThatIsNotRunning() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let outcome = Terminator.run(fixture.target, .block)
        #expect(outcome.killed == 0 && outcome.remaining == 0 && outcome.services.isEmpty)
    }

    @Test(arguments: ["/", "", "relative/path", "/Applications/../sbin/launchd", "/Applications/Foo.app/", "/sbin/launchd",
                      "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"])
    func refusesTargetsItMustNotTouch(path: String) {
        #expect(!Target(path: path).isValid)
        #expect(Terminator.run(Target(path: path), .kill).killed == 0)
    }

    @Test func bundlesOwnTheirContentsButDirectoriesDoNot() {
        let bundle = Target(path: "/Applications/Foo.app")
        #expect(bundle.contains("/Applications/Foo.app/Contents/MacOS/Foo"))
        #expect(!bundle.contains("/Applications/Foo.app.evil/Contents/MacOS/Foo"))
        #expect(!bundle.contains("/Applications/Foo.appendix"))
        let directory = Target(path: "/Library")
        #expect(!directory.contains("/Library/Vendor/daemon"))
        #expect(Target(path: "/Library/Vendor/daemon").contains("/Library/Vendor/daemon"))
    }

    @Test func familyFollowsDescendantsAndSparesTheCaller() {
        let own = getpid()
        let table = [
            ProcessEntry(pid: 100, parent: 1, uid: 501, path: "/Applications/Foo.app/Contents/MacOS/Foo"),
            ProcessEntry(pid: 101, parent: 100, uid: 501, path: "/bin/zsh"),
            ProcessEntry(pid: 102, parent: 101, uid: 501, path: "/usr/bin/ssh"),
            ProcessEntry(pid: own, parent: 101, uid: 501, path: "/Applications/Forcequitter.app/Contents/MacOS/Forcequitter"),
            ProcessEntry(pid: 200, parent: 1, uid: 501, path: "/Applications/Bar.app/Contents/MacOS/Bar"),
            ProcessEntry(pid: 1, parent: 0, uid: 0, path: "/sbin/launchd"),
        ]
        let family = Terminator.family(of: Target(path: "/Applications/Foo.app"), in: table)
        #expect(family.map(\.pid) == [100, 101, 102])
    }
}
