import Darwin
import Foundation
import ProcessesCore
import Testing
@testable import BoostCore

/// A real process of our own to hold back: `sleep`, which does nothing and ends when told.
private final class Sleeper {
    let process = Process()

    init() throws {
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
    }

    deinit {
        kill(process.processIdentifier, SIGCONT)
        process.terminate()
    }

    var pid: pid_t { process.processIdentifier }

    var isStopped: Bool {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return false }
        return info.kp_proc.p_stat == SSTOP
    }

    /// The kernel only tells a process about its own background flag. What it tells about any
    /// process is the priority, and background work runs at the very bottom.
    var isBackground: Bool {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size && info.pti_priority <= 4
    }

    func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

@Suite(.serialized)
struct ThrottleTests {
    @Test func aProcessIsSlowedAndLetGoAgain() throws {
        let sleeper = try Sleeper()
        #expect(!sleeper.isBackground)
        #expect(Throttle.apply(.background, to: sleeper.pid) && sleeper.isBackground)
        #expect(Throttle.lift(.background, from: sleeper.pid) && !sleeper.isBackground)
    }

    @Test func aProcessIsFrozenAndThawed() async throws {
        let sleeper = try Sleeper()
        #expect(Throttle.apply(.frozen, to: sleeper.pid))
        await sleeper.settle { sleeper.isStopped }
        #expect(sleeper.isStopped)
        #expect(Throttle.lift(.frozen, from: sleeper.pid))
        await sleeper.settle { !sleeper.isStopped }
        #expect(!sleeper.isStopped)
    }

    @Test func theSessionAndTheAppItselfAreNeverHeldBack() {
        for pid in [0, 1, getpid()] {
            #expect(!Throttle.apply(.frozen, to: pid) && !Throttle.apply(.background, to: pid))
        }
        #expect(!Throttle.lift(.frozen, from: 1))
        // A process that does not exist is nobody's to hold.
        #expect(!Throttle.apply(.background, to: 99_999_999))
    }

    @Test func whatACrashLeftFrozenIsLetGoByTheNextLaunch() async throws {
        let sleeper = try Sleeper(), started = try #require(Ledger.startTime(of: sleeper.pid))
        Throttle.apply(.frozen, to: sleeper.pid)
        await sleeper.settle { sleeper.isStopped }

        // The number was handed to another process since: that one is not ours to touch.
        var ledger = Ledger()
        ledger.held = [Ledger.Entry(pid: sleeper.pid, started: started - 60, restraint: .frozen)]
        ledger.release()
        #expect(sleeper.isStopped)

        ledger.held = [Ledger.Entry(pid: sleeper.pid, started: started, restraint: .frozen)]
        let stored = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(ledger))
        stored.release()
        await sleeper.settle { !sleeper.isStopped }
        #expect(!sleeper.isStopped)
        #expect(Ledger.startTime(of: 99_999_999) == nil)
    }

    @Test func whatASlowedProgramStartsIsBornSlowedAndLetGoWithIt() async throws {
        // A shell that starts a child on demand, the way a terminal or a browser does.
        let shell = Process(), input = Pipe(), output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "read line; /bin/sleep 60 & echo $!; read line"]
        shell.standardInput = input
        shell.standardOutput = output
        try shell.run()
        let pid = shell.processIdentifier, started = try #require(Ledger.startTime(of: pid))
        #expect(Throttle.apply(.background, to: pid))
        input.fileHandleForWriting.write(Data("\n".utf8))
        let child = try #require(pid_t(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer {
            kill(child, SIGKILL)
            shell.terminate()
        }
        func isBackground(_ pid: pid_t) -> Bool {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.stride)
            return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size && info.pti_priority <= 4
        }
        // It is no `sleep` yet in the moment it is born, and its priority follows a little later.
        func settles(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
            return condition()
        }
        #expect(await settles { isBackground(child) }, "the mark is inherited")
        // Taking it off the parent alone leaves the child slowed for as long as it lives.
        Throttle.lift(.background, from: pid)
        #expect(await settles { !isBackground(pid) } && isBackground(child))
        Throttle.apply(.background, to: pid)

        // The list knows the shell only; what it started since is let go along with it.
        var ledger = Ledger()
        ledger.held = [Ledger.Entry(pid: pid, started: started, restraint: .background)]
        ledger.release()
        #expect(await settles { !isBackground(pid) && !isBackground(child) })
    }

    @Test func frozenProcessesAreGuardedAgainstACrash() throws {
        // Only that arming and re-arming holds; the handler itself runs when the app dies.
        Lifeline.guardFrozen([4242, 4243])
        Lifeline.guardFrozen([])
        Lifeline.guardFrozen(Array(1...1000))
    }
}

struct FamilyTests {
    private func entry(_ pid: pid_t, _ parent: pid_t, _ path: String) -> ProcessEntry {
        ProcessEntry(pid: pid, parent: parent, uid: 501, path: path)
    }

    private func head(_ pid: pid_t, _ bundle: String? = nil) -> Family.Head { Family.Head(pid: pid, bundle: bundle) }

    @Test func anAppIsWhatItStartedWhatIsInItsBundleAndWhatMacOSRunsForIt() {
        let entries = [
            entry(100, 1, "/Applications/Browser.app/Contents/MacOS/Browser"),
            entry(101, 100, "/Applications/Browser.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"),
            // Started by launchd, but out of the same bundle.
            entry(102, 1, "/Applications/Browser.app/Contents/XPCServices/Net.xpc/Contents/MacOS/Net"),
            // Started by a helper, from somewhere else.
            entry(103, 101, "/usr/bin/python3"),
            entry(104, 103, "/bin/sh"),
            // Part of macOS and started by launchd, but at work for the app: what draws its pages.
            entry(105, 1, "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"),
            // Another app whose name merely starts the same way, and an unrelated process.
            entry(200, 1, "/Applications/Browser.app.bak/Contents/MacOS/Browser"),
            entry(300, 1, "/usr/sbin/cfprefsd"),
        ]
        func sort(_ entries: [ProcessEntry], _ heads: Family.Head...) -> [pid_t: [pid_t]] {
            Family.sort(entries, to: heads) { $0 == 105 ? 100 : nil }
        }
        #expect(sort(entries, head(100, "/Applications/Browser.app")) == [100: [100, 101, 102, 103, 104, 105]])
        // A bare executable has only itself and its children.
        #expect(sort(entries, head(103)) == [103: [103, 104]])
        // The caller never ends up in a family, whoever started it.
        #expect(sort(entries + [entry(getpid(), 103, "/bin/test")], head(103)) == [103: [103, 104]])
        #expect(sort(entries).isEmpty && sort([], head(100)).isEmpty)
    }

    @Test func anAppIsNobodysFamilyButItsOwn() {
        let entries = [
            entry(10, 1, "/Applications/Term.app/Contents/MacOS/Term"),
            entry(11, 10, "/bin/zsh"),
            // Started by typing its path: a child of the shell, and what macOS lays at the terminal's door.
            entry(20, 11, "/Applications/Editor.app/Contents/MacOS/Editor"),
            entry(21, 20, "/usr/bin/git"),
            entry(22, 1, "/Applications/Editor.app/Contents/XPCServices/Spell.xpc/Contents/MacOS/Spell"),
            // An app that lies inside another one.
            entry(30, 1, "/Applications/Studio.app/Contents/MacOS/Studio"),
            entry(31, 1, "/Applications/Studio.app/Contents/Developer/Simulator.app/Contents/MacOS/Simulator"),
            entry(32, 1, "/Applications/Studio.app/Contents/Developer/Simulator.app/Contents/XPCServices/Pixels.xpc/Contents/MacOS/Pixels"),
        ]
        let heads = [head(10, "/Applications/Term.app"), head(20, "/Applications/Editor.app"), head(30, "/Applications/Studio.app"),
                     head(31, "/Applications/Studio.app/Contents/Developer/Simulator.app")]
        let families = Family.sort(entries, to: heads) { [20, 21].contains($0) ? 10 : nil }
        #expect(families == [10: [10, 11], 20: [20, 21, 22], 30: [30], 31: [31, 32]])
    }

    @Test func processesThatPointAtEachOtherAreNobodys() {
        let circle = [entry(50, 51, "/bin/a"), entry(51, 50, "/bin/b"), entry(52, 1, "/bin/c"), entry(53, 1, "/bin/d")]
        #expect(Family.sort(circle, to: [head(60)]) { [52: 53, 53: 52][$0] }.isEmpty)
    }

    @Test func whoPlaysSoundAndWhoHandlesTheKeysCanBeAsked() {
        // No assumption about who does right now; the calls have to come back with real processes.
        #expect(Audible.pids().allSatisfy { $0 > 0 } && Gatekeepers.pids().allSatisfy { $0 > 0 })
    }
}

struct CoreTallyTests {
    /// Milliseconds on the fast cores.
    private func times(_ times: [pid_t: UInt64]) -> [pid_t: UInt64] { times.mapValues { $0 * 1_000_000 } }

    @Test func aFamilyTakesWhatItsMembersSpentBetweenTwoLooks() {
        var tally = CoreTally()
        let families: [pid_t: [pid_t]] = [10: [10, 11], 20: [20]]
        #expect(tally.add(times([10: 1000, 11: 0, 20: 50]), families: families, busy: 3, of: 8, at: 100) == nil, "one look has nothing to compare with")
        // Two seconds later: 1.5 s and 0.5 s are one core.
        #expect(tally.add(times([10: 2500, 11: 500, 20: 50]), families: families, busy: 3, of: 8, at: 102) == CoreLoad(count: 8, busy: 3, families: [10: 1, 20: 0]))
        // Evened out with the look before: idle now, it halves.
        #expect(tally.add(times([10: 2500, 11: 500, 20: 50]), families: families, busy: 1, of: 8, at: 104) == CoreLoad(count: 8, busy: 2, families: [10: 0.5, 20: 0]))
        // A process under an old number starts from nothing, one that joined counts from the next look on.
        let next = tally.add(times([10: 3, 11: 500, 12: 9000, 20: 50]), families: [10: [10, 11, 12], 20: [20]], busy: 2, of: 8, at: 106)
        #expect(next == CoreLoad(count: 8, busy: 2, families: [10: 0.25, 20: 0]))
    }

    @Test func aLookAfterALongPauseSaysNothingAboutNow() {
        var tally = CoreTally()
        _ = tally.add(times([10: 0]), families: [10: [10]], busy: 0, of: 4, at: 0)
        #expect(tally.add(times([10: 60_000]), families: [10: [10]], busy: 1, of: 4, at: 60) == nil)
        #expect(tally.add(times([10: 62_000]), families: [10: [10]], busy: 1, of: 4, at: 62)?.families == [10: 1], "and nothing of the pause is left in it")
        // A clock that did not move gives no figure, and no division by nothing.
        #expect(tally.add(times([10: 62_000]), families: [10: [10]], busy: 1, of: 4, at: 62) == nil)
    }

    @Test func thisMacTellsHowLongAProcessWasOnItsFastCores() async throws {
        let own = try #require(FastTime.read([getpid(), -1], isMixed: false)[getpid()])
        #expect(own > 0 && FastTime.read([getpid()])[getpid()].map { $0 <= own + 1_000_000_000 } == true)
        #expect(FastTime.read([1]).isEmpty, "root's processes are not the user's to read")
        let meter = CoreMeter(), heads = [Family.Head(pid: getppid(), bundle: nil)]
        _ = await meter.look(at: heads)
        try await Task.sleep(for: .milliseconds(120))
        let load = try #require(await meter.look(at: heads))
        #expect(load.count > 0 && (0...Double(load.count)).contains(load.busy) && load.families.values.allSatisfy { $0 >= 0 })
    }
}
