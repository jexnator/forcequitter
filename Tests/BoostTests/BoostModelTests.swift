import Darwin
import ForcequitterKit
import Foundation
import Testing
@testable import Boost
@testable import BoostCore
@testable import ModuleKit

/// Apps and processes that exist only here, and a record of what was done to them.
@MainActor
private final class Bench {
    var apps = [
        BoostApp(id: "editor", pid: 10, name: "Editor", path: "/Applications/Editor.app"),
        BoostApp(id: "browser", pid: 20, name: "Browser", path: "/Applications/Browser.app"),
        BoostApp(id: "player", pid: 30, name: "Player", path: "/Applications/Player.app"),
    ]
    var families: [String: [pid_t]] = ["editor": [10], "browser": [20, 21, 22], "player": [30]]
    var front: pid_t? = 10
    var audible: Set<pid_t> = []
    var refuses: Set<pid_t> = []
    /// Everything done, in order: "+" takes hold, "-" lets go.
    var log: [String] = []
    var guarded: [pid_t] = []
    var changed: (@MainActor () -> Void)?
    var energy = Energy(capabilities: "lowpowermode")
    var mode = EnergyMode.automatic
    var modes: [EnergyMode] = []
    var helperAnswers = true

    var world: BoostModel.World {
        BoostModel.World(
            apps: { self.apps }, front: { self.front }, family: { self.families[$0.id] ?? [] },
            apply: { restraint, pid in
                guard !self.refuses.contains(pid) else { return false }
                self.log.append("+\(restraint.rawValue) \(pid)")
                return true
            },
            lift: { restraint, pid in self.log.append("-\(restraint.rawValue) \(pid)") },
            audible: { self.audible }, started: { Double($0) }, guardFrozen: { self.guarded = $0.sorted() },
            energy: energy, energyMode: { MainActor.assumeIsolated { self.mode } },
            setEnergy: { mode in
                await MainActor.run {
                    self.modes.append(mode)
                    guard self.helperAnswers else { return false }
                    self.mode = mode
                    return true
                }
            },
            observe: { changed in
                self.changed = changed
                return { self.changed = nil }
            }
        )
    }

    func bring(_ pid: pid_t) {
        front = pid
        changed?()
    }
}

@MainActor
@Suite(.serialized)
struct BoostModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func model(_ bench: Bench, root: RootAccess.State = .on, isLive: Bool = false) -> (BoostModel, ModuleContext) {
        let context = ModuleContext(host: ModuleHost(root: root), directory: directory, pulse: Pulse())
        return (BoostModel(context: context, world: bench.world, isLive: isLive, userName: "Ada"), context)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theAppInFrontRunsFreeAndTheRestWaits() {
        let bench = Bench(), (model, context) = model(bench)
        model.attention(true)
        #expect(model.headline == Headline(title: "Who gets the machine, Ada?", detail: "Boost lets the app in front run free and makes the rest wait."))
        #expect(model.apps.count == 3 && model.states.isEmpty && context.isClear && bench.log.isEmpty)

        model.setRule(.freeze, for: bench.apps[2])
        #expect(bench.log.isEmpty, "a rule alone does nothing")
        model.setOn(true)
        // The whole family of an app is held back, helpers included.
        #expect(Set(bench.log) == ["+background 20", "+background 21", "+background 22", "+frozen 30"])
        #expect(model.held == ["browser": .background, "player": .frozen] && bench.guarded == [30])
        #expect(model.headline == Headline(title: "Editor has the machine.", detail: "1 slowed, 1 frozen."))
        #expect(model.states.map(\.title) == ["Boost"] && context.notes == ["Follows the app in front"])

        // Nothing is done twice when the same picture comes round again.
        bench.log = []
        bench.changed?()
        #expect(bench.log.isEmpty)

        model.states[0].end()
        #expect(Set(bench.log) == ["-background 20", "-background 21", "-background 22", "-frozen 30"])
        #expect(!model.isOn && model.held.isEmpty && bench.guarded.isEmpty && context.isClear && bench.changed == nil)
    }

    @Test func switchingAppsLetsGoBeforeItTakesHold() {
        let bench = Bench(), (model, _) = model(bench)
        model.setRule(.freeze, for: bench.apps[2])
        model.setOn(true)
        bench.log = []

        // The frozen app comes to the front: it wakes first, then the app left behind is slowed.
        bench.bring(30)
        #expect(bench.log == ["-frozen 30", "+background 10"])
        #expect(model.front?.id == "player" && model.held == ["editor": .background, "browser": .background] && bench.guarded.isEmpty)

        // An app that ended takes its entry along; one that started waits like the rest.
        bench.log = []
        bench.apps.removeAll { $0.id == "browser" }
        bench.apps.append(BoostApp(id: "mail", pid: 40, name: "Mail", path: "/Applications/Mail.app"))
        bench.families["mail"] = [40, 41]
        bench.changed?()
        #expect(Set(bench.log) == ["-background 20", "-background 21", "-background 22", "+background 40", "+background 41"])
        #expect(model.held == ["editor": .background, "mail": .background])
        model.stop()
        #expect(model.held.isEmpty)
    }

    @Test func whatPlaysSoundAndWhatIsSetFreeIsLeftAlone() {
        let bench = Bench(), (model, _) = model(bench)
        // A helper of the browser plays sound: the whole app is spared.
        bench.audible = [22]
        model.setRule(.free, for: bench.apps[2])
        model.setOn(true)
        #expect(bench.log.isEmpty && model.held.isEmpty && model.spared == ["browser"])
        #expect(model.headline.detail == "1 spared for sound.")

        // The sound ends; the next look at the apps holds the browser back.
        bench.audible = []
        bench.changed?()
        #expect(model.held == ["browser": .background] && model.spared.isEmpty)
        // Changing a rule while the boost is on applies at once, and "slow" is the unwritten default.
        model.setRule(.slow, for: bench.apps[2])
        #expect(model.held == ["browser": .background, "player": .background] && model.rule(for: bench.apps[2]) == .slow)
        model.setRule(.freeze, for: bench.apps[1])
        #expect(model.held["browser"] == .frozen && bench.guarded == [20, 21, 22])
        // A process macOS does not let us hold is not counted as held.
        model.setOn(false)
        bench.refuses = [30]
        bench.log = []
        model.setOn(true)
        #expect(!bench.log.contains("+background 30"))
        model.setOn(false)
        #expect(!bench.log.contains("-background 30"))
    }

    @Test func whatIsHeldIsWrittenDownAndACrashIsCleanedUpByTheNextLaunch() async throws {
        let bench = Bench(), (model, _) = model(bench, isLive: true)
        let store = Store<BoostSettings>(file: directory.appending(path: "boost.json"))
        model.setRule(.freeze, for: bench.apps[1])
        model.setOn(true)
        #expect(store.load()?.ledger.held.map(\.pid) == [20, 21, 22, 30])
        #expect(store.load()?.rules == ["browser": .freeze])
        model.setOn(false)
        #expect(store.load()?.ledger.held.isEmpty == true)

        // A run that never got to let go: a real process, frozen, and only the file knows.
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer { sleeper.terminate() }
        let pid = sleeper.processIdentifier, started = try #require(Ledger.startTime(of: pid))
        kill(pid, SIGSTOP)
        var left = BoostSettings()
        left.ledger.held = [Ledger.Entry(pid: pid, started: started, restraint: .frozen)]
        try store.save(left)
        func isStopped() -> Bool {
            var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
            var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            return sysctl(&name, 4, &info, &size, nil, 0) == 0 && info.kp_proc.p_stat == SSTOP
        }
        await settle { isStopped() }
        #expect(isStopped())

        let (next, _) = self.model(Bench(), isLive: true)
        next.start()
        await settle { !isStopped() }
        #expect(!isStopped() && store.load()?.ledger.held.isEmpty == true)
        // The same holds without the module, for `Forcequitter --reset`.
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aBoostLiftsLowPowerModeAndPutsItBack() async {
        let bench = Bench(), (model, _) = model(bench)
        bench.mode = .low
        model.setOn(true)
        await settle { bench.mode == .automatic }
        #expect(bench.modes == [.automatic])
        model.setOn(false)
        await settle { bench.mode == .low }
        #expect(bench.modes == [.automatic, .low])

        // Nothing to lift, nothing asked of the helper.
        bench.modes = []
        bench.mode = .automatic
        model.setOn(true)
        model.setOn(false)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.modes.isEmpty)
    }

    @Test func highPowerModeIsOnlyOfferedWhereTheMacHasIt() async {
        let plain = Bench(), (without, _) = model(plain)
        without.setWantsHighPower(true)
        #expect(!without.wantsHighPower)

        let bench = Bench()
        bench.energy = Energy(capabilities: "powermode")
        let (model, _) = model(bench)
        model.setWantsHighPower(true)
        #expect(model.wantsHighPower && bench.modes.isEmpty, "the wish alone changes nothing")
        model.setOn(true)
        await settle { bench.mode == .high }
        #expect(bench.modes == [.high])
        // Taking the wish back during a boost puts the mode back at once.
        model.setWantsHighPower(false)
        await settle { bench.mode == .automatic }
        model.setWantsHighPower(true)
        await settle { bench.mode == .high }
        model.stop()
        await settle { bench.mode == .automatic }
        #expect(bench.modes == [.high, .automatic, .high, .automatic])
    }

    @Test func energyModesNeedRootAndSayWhenTheHelperIsSilent() async {
        let bench = Bench()
        bench.mode = .low
        let (locked, _) = model(bench, root: .off)
        locked.setOn(true)
        await settle { locked.notice != nil }
        #expect(locked.headline.title == "Low Power Mode stays on." && locked.headline.isAlert && bench.modes.isEmpty)
        // The boost itself needs no root: the apps are held back all the same.
        #expect(locked.held.count == 2)
        locked.setOn(false)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.modes.isEmpty, "what was never changed is not put back")

        let silent = Bench()
        silent.mode = .low
        silent.helperAnswers = false
        let (model, _) = model(silent)
        model.setOn(true)
        await settle { model.notice != nil }
        #expect(model.headline.title == "The energy mode did not change.")
        model.setOn(false)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(silent.modes == [.automatic])
    }

    @Test func thePaletteSwitchesTheBoost() throws {
        let bench = Bench(), (model, _) = model(bench)
        try #require(model.commands(matching: "").first { $0.title == "Boost the app in front" }).run()
        #expect(model.isOn)
        try #require(model.commands(matching: "").first { $0.title == "End boost" }).run()
        #expect(!model.isOn && !model.isSearchable)
    }
}
