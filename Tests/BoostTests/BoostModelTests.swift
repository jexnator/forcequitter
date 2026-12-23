import Darwin
import FansCore
import ForcequitterKit
import Foundation
import Testing
import ToolsCore
@testable import Boost
@testable import BoostCore
@testable import ModuleKit

/// Apps and processes that exist only here, and a record of what was done to them.
@MainActor
private final class Bench {
    var apps = [
        BoostApp(bundle: "editor", pid: 10, name: "Editor", path: "/Applications/Editor.app"),
        BoostApp(bundle: "browser", pid: 20, name: "Browser", path: "/Applications/Browser.app"),
        BoostApp(bundle: "player", pid: 30, name: "Player", path: "/Applications/Player.app"),
    ]
    var families: [pid_t: [pid_t]] = [10: [10], 20: [20, 21, 22], 30: [30]]
    var front: pid_t? = 10
    var audible: Set<pid_t> = []
    var gatekeepers: Set<pid_t> = []
    /// Who has the fast cores, look after look. The last one stays.
    var loads: [CoreLoad?] = [nil]
    var hasFans = true
    /// What the helper says to a plan for the fans, and what became of the lines to it.
    var fans: FanReport? = FanReport(state: .held)
    var plans: [FansCall] = []
    var openLines = 0
    var fansLoss: (@Sendable () -> Void)?
    var refuses: Set<pid_t> = []
    /// Everything done, in order: "+" takes hold, "-" lets go.
    var log: [String] = []
    var guarded: [pid_t] = []
    var changed: (@MainActor () -> Void)?
    var energy = Energy(capabilities: "lowpowermode")
    /// What macOS is set to on the battery and on the charger, and which of the two it runs on.
    var profile: EnergyProfile = [.battery: .automatic, .charger: .automatic]
    var isSaving = false
    /// Everything the helper was asked to set.
    var profiles: [EnergyProfile] = []
    var helperAnswers = true

    var world: BoostModel.World {
        BoostModel.World(
            apps: { self.apps }, front: { self.front }, families: { _ in self.families },
            apply: { restraint, pid in
                guard !self.refuses.contains(pid) else { return false }
                self.log.append("+\(restraint.rawValue) \(pid)")
                return true
            },
            lift: { restraint, pid in self.log.append("-\(restraint.rawValue) \(pid)") },
            audible: { self.audible }, gatekeepers: { self.gatekeepers }, started: { Double($0) }, guardFrozen: { self.guarded = $0.sorted() },
            measure: { _ in await MainActor.run { self.loads.count > 1 ? self.loads.removeFirst() : self.loads[0] } },
            energy: energy, energyProfile: { await MainActor.run { self.profile } }, isSaving: { MainActor.assumeIsolated { self.isSaving } },
            setEnergy: { profile in
                await MainActor.run {
                    self.profiles.append(profile)
                    guard self.helperAnswers else { return false }
                    self.profile = profile
                    return true
                }
            },
            hasFans: hasFans, connectFans: { onLoss in
                MainActor.assumeIsolated {
                    self.fansLoss = onLoss
                    self.openLines += 1
                }
                return HelperLine(send: { call in
                    await MainActor.run {
                        self.plans.append(call)
                        return self.fans
                    }
                }, close: { MainActor.assumeIsolated { self.openLines -= 1 } })
            }, observe: { changed in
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
    private let pulse = Pulse()

    private func pulseBeat() { for _ in 0..<2 { pulse.beat() } }

    private func model(_ bench: Bench, root: RootAccess.State = .on, isLive: Bool = false) -> (BoostModel, ModuleContext) {
        let context = ModuleContext(host: ModuleHost(root: root), directory: directory, pulse: pulse)
        return (BoostModel(context: context, world: bench.world, isLive: isLive, userName: "Ada"), context)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theAppInFrontRunsFreeAndTheRestWaits() {
        let bench = Bench(), (model, context) = model(bench)
        model.attention(true)
        model.attention(false)
        #expect(model.headline == Headline(title: "Who gets the machine, Ada?", detail: "Boost lets the app in front run free and makes the rest wait."))
        #expect(model.apps.count == 3 && model.states.isEmpty && context.isClear && bench.log.isEmpty)

        model.setRule(.freeze, for: bench.apps[2])
        #expect(bench.log.isEmpty, "a rule alone does nothing")
        model.setOn(true)
        // The whole family of an app is held back, helpers included.
        #expect(Set(bench.log) == ["+background 20", "+background 21", "+background 22", "+frozen 30"])
        #expect(model.held == [20: .background, 30: .frozen] && bench.guarded == [30])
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
        #expect(model.front?.name == "Player" && model.held == [10: .background, 20: .background] && bench.guarded.isEmpty)

        // An app that ended takes its entry along; one that started waits like the rest.
        bench.log = []
        bench.apps.removeAll { $0.pid == 20 }
        bench.families[20] = nil
        bench.apps.append(BoostApp(bundle: "mail", pid: 40, name: "Mail", path: "/Applications/Mail.app"))
        bench.families[40] = [40, 41]
        bench.changed?()
        #expect(Set(bench.log) == ["-background 20", "-background 21", "-background 22", "+background 40", "+background 41"])
        #expect(model.held == [10: .background, 40: .background])
        model.stop()
        #expect(model.held.isEmpty)
    }

    @Test func whatPlaysSoundAndWhatIsSetFreeIsLeftAlone() {
        let bench = Bench(), (model, _) = model(bench)
        // A helper of the browser plays sound: the whole app is spared.
        bench.audible = [22]
        model.setRule(.free, for: bench.apps[2])
        model.setOn(true)
        #expect(bench.log.isEmpty && model.held.isEmpty && model.spared == [20: .sound])
        #expect(model.headline.detail == "1 spared.")

        // The sound ends; the next look at the apps holds the browser back.
        bench.audible = []
        bench.changed?()
        #expect(model.held == [20: .background] && model.spared.isEmpty)
        // Changing a rule while the boost is on applies at once, and "slow" is the unwritten default.
        model.setRule(.slow, for: bench.apps[2])
        #expect(model.held == [20: .background, 30: .background] && model.rule(for: bench.apps[2]) == .slow)
        model.setRule(.freeze, for: bench.apps[1])
        #expect(model.held[20] == .frozen && bench.guarded == [20, 21, 22])
        // A process macOS does not let us hold is not counted as held.
        model.setOn(false)
        bench.refuses = [30]
        bench.log = []
        model.setOn(true)
        #expect(!bench.log.contains("+background 30") && model.held == [20: .frozen])
        model.setOn(false)
        #expect(!bench.log.contains("-background 30"))
    }

    @Test func whatASlowedAppStartedMeanwhileIsLetGoWithIt() {
        let bench = Bench(), (model, _) = model(bench)
        model.setOn(true)
        #expect(model.held == [20: .background, 30: .background])
        // The browser opens a tab in the background. It is born slowed, and nobody tells the app.
        bench.families[20] = [20, 21, 22, 23]
        bench.log = []
        bench.bring(20)
        #expect(Set(bench.log) == ["-background 20", "-background 21", "-background 22", "-background 23", "+background 10"])
        // The same at the end of the boost, for one that was started since the last change of apps.
        bench.families[30] = [30, 31]
        bench.log = []
        model.setOn(false)
        #expect(Set(bench.log).isSuperset(of: ["-background 10", "-background 30", "-background 31"]) && !bench.log.contains { $0.hasPrefix("+") })
        // With nothing held there is nothing to do, and nobody is asked.
        bench.log = []
        model.enforce()
        #expect(bench.log.isEmpty)
    }

    @Test func whoHandlesTheKeysOfTheMacIsNeverHeldBack() {
        let bench = Bench(), (model, _) = model(bench)
        // Frozen, a tool that every key press passes through would take the keyboard with it.
        bench.gatekeepers = [30]
        model.setRule(.freeze, for: bench.apps[2])
        model.setOn(true)
        #expect(model.held == [20: .background] && model.spared == [30: .keys] && bench.guarded.isEmpty)
    }

    @Test func theMenuBarIsLeftAloneUnlessTheUserSaysOtherwise() {
        let bench = Bench(), (model, _) = model(bench)
        let sync = BoostApp(bundle: "sync", pid: 50, name: "Sync", path: "/Applications/Sync.app", isInMenuBar: true)
        let finder = BoostApp(bundle: "com.apple.finder", pid: 60, name: "Finder", path: "/System/Library/CoreServices/Finder.app")
        bench.apps += [sync, finder]
        bench.families[50] = [50, 51]
        bench.families[60] = [60]
        #expect(model.rule(for: sync) == .free && model.rule(for: finder) == .free && model.rule(for: bench.apps[1]) == .slow)
        model.setOn(true)
        #expect(model.held == [20: .background, 30: .background])
        model.setRule(.freeze, for: sync)
        model.setRule(.slow, for: finder)
        #expect(model.held == [20: .background, 30: .background, 50: .frozen, 60: .background] && bench.guarded == [50, 51])

        // Something from the menu bar in front, such as a search field: it runs free, and so does
        // the app the user works with.
        bench.bring(50)
        #expect(model.front?.name == "Editor" && model.held == [20: .background, 30: .background, 60: .background])
        // A program that is on no list at all changes nothing either.
        bench.bring(999)
        #expect(model.front?.name == "Editor" && model.held[10] == nil && model.held[50] == .frozen)
    }

    @Test func thePageTellsWhatABoostWouldWinAndWhatItWon() async {
        let bench = Bench(), (model, context) = model(bench)
        model.start()
        #expect(model.rest == nil && model.restBefore == nil)
        bench.loads = [nil, CoreLoad(count: 8, busy: 6, families: [10: 2, 20: 0.4, 30: 2.6]), CoreLoad(count: 8, busy: 3.5, families: [10: 3, 20: 0, 30: 0.1])]
        context.watch(true)
        model.attention(true)
        #expect(model.apps.map(\.name) == ["Editor", "Browser", "Player"], "by name, as long as nothing is known")
        // The second look comes by itself, long before the clock.
        for _ in 0..<400 where model.cores == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.rest == 3 && model.cores?.busy == 6)
        #expect(model.apps.map(\.name) == ["Player", "Editor", "Browser"], "the hardest worker first")

        model.setOn(true)
        #expect(model.restBefore == 3)
        pulseBeat()
        await settle { model.cores?.busy == 3.5 }
        #expect(model.rest == 0.1 && model.restBefore == 3)
        #expect(model.apps.map(\.name) == ["Player", "Editor", "Browser"], "the order stays, whatever the figures do")
        // Another app comes to the front: compared is the same set of apps, then and now.
        bench.bring(30)
        #expect(model.restBefore == 2.4 && model.rest == 3)

        // Out of sight the figure ages, and an old one is worse than none.
        model.attention(false)
        #expect(model.cores == nil && model.rest == nil)
        // A boost that begins unseen has nothing to compare with.
        model.setOn(false)
        model.setOn(true)
        #expect(model.restBefore == nil)
        model.stop()
        context.revoke()
    }

    @Test func theFansRunAheadOfTheHeatForAsLongAsTheBoostLasts() async throws {
        let bench = Bench(), (model, _) = model(bench)
        model.setWantsAir(true)
        #expect(model.wantsAir && bench.openLines == 0, "the wish alone takes no fans")
        model.setOn(true)
        await settle { model.hasAir }
        #expect(bench.plans == [.hold(.cool)] && bench.openLines == 1 && model.hasAir)
        // Changing the wish during a boost applies at once, both ways.
        model.setWantsAir(false)
        #expect(!model.hasAir && bench.openLines == 0)
        model.setWantsAir(true)
        await settle { model.hasAir }
        model.setOn(false)
        #expect(!model.hasAir && bench.openLines == 0 && model.wantsAir)

        // The helper gives them back on its own judgement: the boost goes on, and the user hears of it.
        model.setOn(true)
        await settle { model.hasAir }
        bench.fansLoss?()
        await settle { model.notice != nil }
        #expect(model.isOn && !model.hasAir && model.headline.title == "macOS has the fans again.")
        model.stop()
        // Off and on faster than the helper answers: one line is open, and it belongs to the last boost.
        for _ in 0..<4 {
            model.setOn(true)
            model.setOn(false)
        }
        model.setOn(true)
        await settle { model.hasAir }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.hasAir && bench.openLines == 1)
        model.stop()
        #expect(bench.openLines == 0)
    }

    @Test func fansThatCannotBeHadDoNotKeepTheBoostFromWorking() async throws {
        let bench = Bench()
        bench.fans = FanReport(state: .refused, detail: "fan 1, manual mode: controller 0x86")
        let (model, _) = model(bench)
        model.setWantsAir(true)
        model.setOn(true)
        await settle { model.notice != nil }
        #expect(model.headline.title == "The fans stay with macOS." && model.isOn && model.held.count == 2 && bench.openLines == 0)

        let (locked, context) = self.model(Bench(), root: .off)
        locked.setWantsAir(true)
        locked.setOn(true)
        #expect(locked.headline.title == "Fans need root access." && locked.held.count == 2)
        context.host.onUnlock = { context.host.setRoot(true) }
        try #require(locked.headline.offer).run()
        await settle { locked.hasAir }
        #expect(locked.hasAir)
        locked.stop()

        let fanless = Bench()
        fanless.hasFans = false
        let (quiet, _) = self.model(fanless)
        quiet.setWantsAir(true)
        #expect(!quiet.wantsAir)
    }

    @Test func theKeysSwitchTheBoostFromAnyApp() throws {
        let bench = Bench(), (model, context) = model(bench)
        var said: [Headline] = []
        context.host.onAnnounce = { said.append($0) }
        model.start()
        #expect(context.host.shortcuts.entries.contains { $0.id == "boost.toggle" })
        model.toggle()
        #expect(model.isOn && said.last?.title == "Editor has the machine." && said.last?.detail == "2 slowed.")
        model.toggle()
        #expect(!model.isOn && said.last?.title == "The boost is over.")
    }

    @Test func settingsFromBeforeTheFansAreStillRead() throws {
        let old = #"{"ledger": {"held": []}, "rules": {"browser": "free"}, "wantsHighPower": true}"#
        let settings = try JSONDecoder().decode(BoostSettings.self, from: Data(old.utf8))
        #expect(settings.rules == ["browser": .free] && settings.wantsHighPower && !settings.wantsAir && settings.energy == nil)
        var next = settings
        next.wantsAir = true
        #expect(try JSONDecoder().decode(BoostSettings.self, from: JSONEncoder().encode(next)) == next)
    }

    @Test func aStartWithNothingToClearUpWritesNothing() {
        let (model, _) = model(Bench(), isLive: true)
        model.start()
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "boost.json").path))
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

    @Test func aBoostLiftsLowPowerModeAndPutsItBackWhereItWas() async {
        let bench = Bench(), (model, _) = model(bench)
        // Saving on the battery only, as most people have it.
        let usual: EnergyProfile = [.battery: .low, .charger: .automatic], free: EnergyProfile = [.battery: .automatic, .charger: .automatic]
        bench.profile = usual
        model.setOn(true)
        await settle { bench.profile == free }
        #expect(bench.profiles == [free])
        model.setOn(false)
        await settle { bench.profile == usual }
        #expect(bench.profiles == [free, usual])

        // Nothing to lift, nothing asked of the helper.
        bench.profiles = []
        bench.profile = free
        model.setOn(true)
        model.setOn(false)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.profiles.isEmpty)
    }

    @Test func switchingTheModuleOffOrQuittingPutsTheModesBackToo() async {
        let bench = Bench(), usual: EnergyProfile = [.battery: .low, .charger: .low]
        bench.profile = usual
        let host: ModuleHost
        do {
            let (model, context) = model(bench)
            host = context.host
            model.setOn(true)
            await host.finished()
            #expect(bench.profile == [.battery: .automatic, .charger: .automatic])
            model.stop()
            context.revoke()
        }
        // Nobody holds the model any more, and still it is carried through.
        #expect(!host.isFinished)
        await host.finished()
        #expect(bench.profile == usual)
    }

    @Test func aModeThatCouldNotBePutBackIsNotForgotten() async throws {
        let bench = Bench(), usual: EnergyProfile = [.battery: .low, .charger: .automatic], free: EnergyProfile = [.battery: .automatic, .charger: .automatic]
        bench.profile = usual
        let (model, context) = model(bench, isLive: true)
        let store = Store<BoostSettings>(file: directory.appending(path: "boost.json"))
        model.setOn(true)
        await context.host.finished()
        bench.helperAnswers = false
        model.setOn(false)
        await context.host.finished()
        #expect(model.headline.title == "The energy mode is still changed." && bench.profile == free)
        #expect(store.load()?.energy == EnergyChange(before: usual, raised: free))
        // Another boost on top of it does not take the changed modes for the usual ones.
        bench.helperAnswers = true
        model.setOn(true)
        await context.host.finished()
        #expect(bench.profile == free && store.load()?.energy?.before == usual)
        // And if this run never ends in order, the next launch puts them back.
        let (next, later) = self.model(bench, isLive: true)
        next.start()
        await later.host.finished()
        #expect(bench.profile == usual && store.load()?.energy == nil)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aModeSomebodyChoseMeanwhileIsNewerThanTheOneBefore() async {
        let bench = Bench(), (model, _) = model(bench)
        bench.profile = [.battery: .low, .charger: .low]
        model.setOn(true)
        await settle { bench.profile[.charger] == .automatic }
        // The user goes to System Settings while the boost is on.
        bench.profile = [.battery: .low, .charger: .automatic]
        model.setOn(false)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.profiles.count == 1 && bench.profile == [.battery: .low, .charger: .automatic])
    }

    @Test func aBoostThatIsOverBeforeItBeganLeavesTheModesAsTheyWere() async {
        let bench = Bench(), (model, _) = model(bench)
        bench.profile = [.battery: .low, .charger: .low]
        for _ in 0..<5 {
            model.setOn(true)
            model.setOn(false)
        }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(bench.profile == [.battery: .low, .charger: .low])
        // On again right after off: one change after the other, and the boost has the last word.
        model.setOn(true)
        model.setOn(false)
        model.setOn(true)
        await settle { bench.profile == [.battery: .automatic, .charger: .automatic] }
        #expect(bench.profile == [.battery: .automatic, .charger: .automatic])
        model.stop()
        await settle { bench.profile == [.battery: .low, .charger: .low] }
        #expect(bench.profile == [.battery: .low, .charger: .low])
    }

    @Test func highPowerModeIsOnlyOfferedWhereTheMacHasIt() async {
        let plain = Bench(), (without, _) = model(plain)
        without.setWantsHighPower(true)
        #expect(!without.wantsHighPower)

        let bench = Bench(), high: EnergyProfile = [.battery: .high, .charger: .high], usual = bench.profile
        bench.energy = Energy(capabilities: "powermode")
        let (model, _) = model(bench)
        model.setWantsHighPower(true)
        #expect(model.wantsHighPower && bench.profiles.isEmpty, "the wish alone changes nothing")
        model.setOn(true)
        await settle { bench.profile == high }
        #expect(bench.profiles == [high])
        // Taking the wish back during a boost puts the mode back at once.
        model.setWantsHighPower(false)
        await settle { bench.profile == usual }
        model.setWantsHighPower(true)
        await settle { bench.profile == high }
        model.stop()
        await settle { bench.profile == usual }
        #expect(bench.profiles == [high, usual, high, usual])
    }

    @Test func energyModesNeedRootAndSayWhenTheHelperIsSilent() async throws {
        let bench = Bench()
        bench.profile = [.battery: .low, .charger: .low]
        bench.isSaving = true
        let (locked, context) = model(bench, root: .off)
        locked.setOn(true)
        await settle { locked.notice != nil }
        #expect(locked.headline.title == "Low Power Mode stays on." && locked.headline.isAlert && bench.profiles.isEmpty)
        // The boost itself needs no root: the apps are held back all the same.
        #expect(locked.held.count == 2)
        // The lock is offered right there, and what was missing is done once it is open.
        context.host.onUnlock = { context.host.setRoot(true) }
        try #require(locked.headline.offer).run()
        await settle { bench.profile[.battery] == .automatic }
        #expect(bench.profile == [.battery: .automatic, .charger: .automatic])
        locked.setOn(false)
        await settle { bench.profile[.battery] == .low }
        #expect(bench.profile == [.battery: .low, .charger: .low])

        // Saving on the battery while the charger is in: nothing is held back, so nothing is said.
        let plugged = Bench()
        plugged.profile = [.battery: .low, .charger: .automatic]
        let (quiet, _) = model(plugged, root: .off)
        quiet.setOn(true)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(quiet.notice == nil && plugged.profiles.isEmpty)

        let silent = Bench()
        silent.profile = [.battery: .low, .charger: .low]
        silent.helperAnswers = false
        let (model, _) = model(silent)
        model.setOn(true)
        await settle { model.notice != nil }
        #expect(model.headline.title == "The energy mode did not change.")
        model.setOn(false)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(silent.profiles.count == 1, "what was never changed is not put back")
    }

    @Test func thePaletteSwitchesTheBoost() throws {
        let bench = Bench(), (model, _) = model(bench)
        try #require(model.commands(matching: "").first { $0.title == "Boost the app in front" }).run()
        #expect(model.isOn)
        try #require(model.commands(matching: "").first { $0.title == "End boost" }).run()
        #expect(!model.isOn && !model.isSearchable)
    }
}
