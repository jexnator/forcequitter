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

    @Test func anAppIsEverythingInItsBundleAndWhatThatStarted() {
        let entries = [
            entry(100, 1, "/Applications/Browser.app/Contents/MacOS/Browser"),
            entry(101, 100, "/Applications/Browser.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"),
            // Started by launchd, but out of the same bundle.
            entry(102, 1, "/Applications/Browser.app/Contents/XPCServices/Net.xpc/Contents/MacOS/Net"),
            // Started by a helper, from somewhere else.
            entry(103, 101, "/usr/bin/python3"),
            entry(104, 103, "/bin/sh"),
            // Another app whose name merely starts the same way, and an unrelated process.
            entry(200, 1, "/Applications/Browser.app.bak/Contents/MacOS/Browser"),
            entry(300, 1, "/usr/sbin/cfprefsd"),
        ]
        #expect(Family.pids(of: 100, bundle: "/Applications/Browser.app", in: entries) == [100, 101, 102, 103, 104])
        // A bare executable has only itself and its children.
        #expect(Family.pids(of: 103, bundle: nil, in: entries) == [103, 104])
        // The caller never ends up in a family, whoever started it.
        #expect(Family.pids(of: 103, bundle: nil, in: entries + [entry(getpid(), 103, "/bin/test")]) == [103, 104])
    }

    @Test func whoPlaysSoundCanBeAsked() {
        // No assumption about what plays right now; the call has to come back with real processes.
        #expect(Audible.pids().allSatisfy { $0 > 0 })
    }
}

struct EnergyTests {
    private let current = Energy(capabilities: "Capabilities for AC Power:\n displaysleep\n powermode\n lowpowermode\n womp\n")
    private let older = Energy(capabilities: " lowpowermode\n highpowermode\n")
    private let plain = Energy(capabilities: "Capabilities for AC Power:\n displaysleep\n lowpowermode\n")
    private let desktop = Energy(capabilities: " displaysleep\n womp\n")

    @Test func aMacOnlyHasTheModesItLists() {
        #expect(current.hasHigh && current.hasLow && older.hasHigh && older.hasLow)
        #expect(!plain.hasHigh && plain.hasLow && !desktop.hasHigh && !desktop.hasLow)
        // A word that only contains the name is not the switch.
        #expect(!Energy(capabilities: " nopowermode\n powermodes\n").hasHigh)
    }

    @Test func everyModeBecomesTheArgumentsThisMacUnderstands() {
        #expect(current.arguments(for: .high) == ["-a", "powermode", "2"])
        #expect(current.arguments(for: .low) == ["-a", "powermode", "1"])
        #expect(current.arguments(for: .automatic) == ["-a", "powermode", "0"])
        #expect(older.arguments(for: .high) == ["-a", "lowpowermode", "0", "highpowermode", "1"])
        #expect(older.arguments(for: .automatic) == ["-a", "lowpowermode", "0", "highpowermode", "0"])
        #expect(plain.arguments(for: .low) == ["-a", "lowpowermode", "1"])
        #expect(plain.arguments(for: .automatic) == ["-a", "lowpowermode", "0"])
        // A mode the Mac does not have is refused, not approximated.
        #expect(plain.arguments(for: .high) == nil)
        for mode in EnergyMode.allCases { #expect(desktop.arguments(for: mode) == nil) }
    }

    @Test func theModeInUseIsReadFromTheSettings() {
        #expect(Energy.mode(in: "Currently in use:\n standby 1\n powermode 2\n lowpowermode 0\n") == .high)
        #expect(Energy.mode(in: " powermode            1\n") == .low)
        #expect(Energy.mode(in: " lowpowermode         1\n hibernatemode 3\n") == .low)
        #expect(Energy.mode(in: " lowpowermode 0\n highpowermode 1\n") == .high)
        #expect(Energy.mode(in: " lowpowermode 0\n") == .automatic && Energy.mode(in: "") == .automatic)
    }

    @Test func thisMacAnswersAndTheHelperRefusesWhatItDoesNotHave() {
        let energy = Energy.probe()
        #expect(EnergyMode.allCases.contains(Energy.current()))
        // Refused before any tool runs; a Mac that has the mode is not tested here, since that
        // would change its settings.
        if !energy.hasHigh { #expect(!BoostCall.energy(.high).perform()) }
    }
}
