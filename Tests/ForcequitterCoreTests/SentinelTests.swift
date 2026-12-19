import Foundation
import Testing
import TestSupport
@testable import ForcequitterCore

@Suite struct SentinelTests {
    @Test func reportsABlockedProgramTheMomentItStarts() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let hits = Recorder<Target>()
        let sentinel = Sentinel { hits.record($0) }
        sentinel.watch([fixture.target])
        usleep(150_000)   // let the initial scan attach to the running system
        #expect(hits.values.isEmpty)

        let started = Date()
        let process = try fixture.launch()
        #expect(eventually { !hits.values.isEmpty })
        #expect(hits.values.first == fixture.target)
        #expect(Date().timeIntervalSince(started) < 0.25)
        // Detection must not depend on the process dying by itself.
        #expect(process.isRunning)
    }

    @Test func findsProgramsAlreadyRunningWhenTheWatchBegins() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.launch()
        #expect(eventually { !fixture.running.isEmpty })

        let hits = Recorder<Target>()
        let sentinel = Sentinel { hits.record($0) }
        sentinel.watch([fixture.target])
        #expect(eventually { hits.values == [fixture.target] })
    }

    @Test func catchesAProcessThatExecsIntoABlockedBinary() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let hits = Recorder<Target>()
        let sentinel = Sentinel { hits.record($0) }
        sentinel.watch([fixture.target])
        usleep(150_000)

        // The shell first lingers under its own path, then replaces itself with the blocked binary.
        try run("/bin/bash", ["-c", "/bin/sleep 0.3; exec '\(fixture.executable)'"])
        #expect(eventually { !hits.values.isEmpty })
    }

    @Test func staysSilentForEverythingElseAndAfterBeingCleared() throws {
        let blocked = try Fixture(), other = try Fixture()
        defer { blocked.remove(); other.remove() }
        let hits = Recorder<Target>()
        let sentinel = Sentinel { hits.record($0) }
        sentinel.watch([blocked.target])
        usleep(150_000)
        try other.launch()
        usleep(300_000)
        #expect(hits.values.isEmpty)

        sentinel.watch([])
        usleep(50_000)
        try blocked.launch()
        usleep(300_000)
        #expect(hits.values.isEmpty)
    }
}
