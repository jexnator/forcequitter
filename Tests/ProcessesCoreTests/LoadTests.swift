import Darwin
import Testing
import TestSupport
@testable import ProcessesCore

struct LoadTests {
    private func program(_ name: String, _ pids: pid_t...) -> Program {
        let path = "/Applications/\(name).app/Contents/MacOS/\(name)"
        return Program(id: "/Applications/\(name).app", name: name, kind: .app, processes: pids.map { ProcessEntry(pid: $0, parent: 1, uid: 501, path: path) })
    }

    /// Milliseconds of processor time and megabytes.
    private func usage(_ time: UInt64, _ memory: UInt64? = 100) -> Usage {
        Usage(time: time * 1_000_000, memory: memory.map { $0 << 20 })
    }

    @Test func aProgramTakesWhatItsProcessesTookBetweenTwoLooks() {
        var meter = LoadMeter()
        let huddle = program("Huddle", 10, 11), notes = program("Notes", 20), quiet = program("Quiet", 30)
        let programs = [huddle, notes, quiet]
        let first = meter.loads(of: programs, from: [10: usage(1000), 11: usage(500, 40), 20: usage(9000, 7)], at: 100)
        // One look tells the memory and not yet the load, and nothing at all of what cannot be read.
        #expect(first == [huddle.id: Load(cores: nil, memory: 140 << 20), notes.id: Load(cores: nil, memory: 7 << 20)])

        // Two seconds later: 1.5 s and 0.5 s of work are one core.
        let second = meter.loads(of: programs, from: [10: usage(2500), 11: usage(1000, 40), 20: usage(9002, 7)], at: 102)
        #expect(second[huddle.id]?.cores == 1 && second[huddle.id]?.effort == "100 %" && second[huddle.id]?.weight == "140 MB")
        // Less than one percent is no news.
        #expect(second[notes.id]?.cores == 0 && second[notes.id]?.effort == nil && second[notes.id]?.weight == "7 MB")

        // Evened out with the look before: idle now, it halves.
        #expect(meter.loads(of: programs, from: [10: usage(2500), 11: usage(1000)], at: 104)[huddle.id]?.cores == 0.5)
        // A process under an old id starts from nothing instead of counting backwards.
        #expect(meter.loads(of: programs, from: [10: usage(3), 11: usage(1000)], at: 106)[huddle.id]?.cores == 0.25)
        // A clock that did not move gives no load, and no division by nothing.
        #expect(meter.loads(of: programs, from: [10: usage(900)], at: 106)[huddle.id]?.cores == nil)
    }

    @Test func aLookAfterALongPauseSaysNothingAboutNow() {
        var meter = LoadMeter()
        let huddle = program("Huddle", 10)
        _ = meter.loads(of: [huddle], from: [10: usage(0)], at: 0)
        #expect(meter.loads(of: [huddle], from: [10: usage(60_000)], at: 60)[huddle.id]?.cores == nil, "what came in between is not averaged into it")
        #expect(meter.loads(of: [huddle], from: [10: usage(61_000)], at: 62)[huddle.id]?.cores == 0.5)
    }

    @Test func whereOnlyTheTimeIsKnownTheMemoryStaysOpen() {
        var meter = LoadMeter()
        let daemon = program("Daemon", 40)
        _ = meter.loads(of: [daemon], from: [40: usage(0, nil)], at: 0)
        let load = meter.loads(of: [daemon], from: [40: usage(4720, nil)], at: 2)[daemon.id]
        #expect(load == Load(cores: 2.36, memory: nil) && load?.effort == "236 %" && load?.weight == nil)
        #expect(Load(cores: nil, memory: 3_100 << 20).weight == "3.0 GB" && Load(cores: nil, memory: 12_288).weight == "1 MB")
    }

    @Test func readsWhatPsSaysOfTheProcessesOfOthers() {
        let report = """
              1     0   2:17.92
            342     0 1201:05.07
            600   501   0:01.74
            610    88   0:00,40
             ab     0   0:01.00
            620     0   junk
        """
        #expect(Usage.parse(report, without: 501) == [
            1: Usage(time: 137_920_000_000, memory: nil),
            342: Usage(time: 72_065_070_000_000, memory: nil),
            610: Usage(time: 400_000_000, memory: nil),
        ])
        #expect(Usage.parse("", without: 0).isEmpty)
    }

    @Test func readsThisProcessAndHearsOfTheOnesOfOthers() throws {
        let own = try #require(Usage.read([getpid(), -1])[getpid()])
        #expect(own.time > 0 && (own.memory ?? 0) > 1 << 20)
        // launchd belongs to root: this process may not read it, `ps` may.
        #expect(Usage.read([1]).isEmpty)
        let others = Usage.overheard(by: getuid())
        #expect((others[1]?.time ?? 0) > 0 && others[1]?.memory == nil && others[getpid()] == nil)
    }

    @Test func aProcessThatWasToldToStandStillIsFrozen() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let process = try fixture.launch()
        #expect(eventually { !fixture.running.isEmpty })
        func isStopped() -> Bool { ProcessTable.snapshot().first { $0.pid == process.processIdentifier }?.isStopped == true }
        #expect(!isStopped())
        kill(process.processIdentifier, SIGSTOP)
        #expect(eventually { isStopped() })
        kill(process.processIdentifier, SIGCONT)
        #expect(eventually { !isStopped() })
    }

    @Test func nobodyIsNamedAfterASingleLook() {
        var streak = Streak<String>()
        #expect(streak.note(["a", "b"]).isEmpty)
        #expect(streak.note(["a"]) == ["a"])
        // Once missed, it starts over.
        #expect(streak.note(["b"]).isEmpty && streak.note(["a", "b"]) == ["b"])
    }
}
