import ForcequitterKit
import Foundation
import Testing
@testable import ModuleKit
@testable import Tools
@testable import ToolsCore

/// Everything the tools would touch, written down instead of done.
@MainActor
private final class Bench {
    var holds: [Bool] = []
    var releases = 0
    var refusesHold = false
    var microphone: [Bool] = []
    var volumes = ["Backup", "T7"]
    var stuck: Set<String> = []
    var isDark = false
    var allowsDark = true
    var power: PowerProfile = [.battery: [.powernap: false, .tcpkeepalive: true], .charger: [.powernap: true, .tcpkeepalive: true, .womp: true]]
    var powerCalls: [(PowerSource, [PowerSwitch: Bool])] = []
    var helperAnswers = true
    var bluetoothIsOn: Bool? = true
    var bluetoothSet: [Bool] = []
    var hasBluetooth = true
    var canTakeKeys = false
    let now = Date(timeIntervalSince1970: 1_797_775_200)

    var world: ToolsModel.World {
        ToolsModel.World(
            hold: { display in
                guard !self.refusesHold else { return false }
                self.holds.append(display)
                return true
            },
            release: { self.releases += 1 },
            lockMicrophone: { self.microphone.append($0) },
            volumes: { self.volumes.map { Volume(url: URL(fileURLWithPath: "/Volumes/\($0)"), name: $0) } },
            eject: { volume in
                guard !self.stuck.contains(volume.name) else { return false }
                self.volumes.removeAll { $0 == volume.name }
                return true
            },
            isDark: { self.isDark },
            setDark: { isDark in
                await MainActor.run {
                    guard self.allowsDark else { return false }
                    self.isDark = isDark
                    return true
                }
            },
            power: { MainActor.assumeIsolated { self.power } },
            setPower: { source, switches in
                await MainActor.run {
                    self.powerCalls.append((source, switches))
                    guard self.helperAnswers else { return false }
                    self.power[source]?.merge(switches) { $1 }
                    return true
                }
            },
            bluetooth: (hasBluetooth, { self.bluetoothIsOn }, { self.bluetoothSet.append($0); self.bluetoothIsOn = $0 }),
            canTakeKeys: { self.canTakeKeys },
            now: { self.now }
        )
    }
}

@MainActor
@Suite(.serialized)
struct ToolsModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func model(_ bench: Bench, root: RootAccess.State = .on, isLive: Bool = false) -> ToolsModel {
        ToolsModel(context: ModuleContext(host: ModuleHost(root: root), directory: directory, pulse: Pulse()), world: bench.world, isLive: isLive, userName: "Ada")
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func keepingAwakeHoldsOneAssertionAndSaysUntilWhen() {
        let bench = Bench(), model = model(bench)
        #expect(model.headline.title == "What do you need, Ada?" && model.states.isEmpty)

        model.stayAwake(true, minutes: 90)
        #expect(model.isAwake && model.awakeUntil == bench.now.addingTimeInterval(5400) && bench.holds == [false])
        #expect(model.states.map(\.title) == ["Awake until " + bench.now.addingTimeInterval(5400).formatted(date: .omitted, time: .shortened)])

        // The display is to stay on as well: another kind of assertion, for the time that is left.
        model.setKeepsDisplay(true)
        #expect(bench.holds == [false, true] && model.awakeUntil == bench.now.addingTimeInterval(5400))
        model.stayAwake(true)
        #expect(model.awakeUntil == nil && model.states.map(\.title) == ["Awake"] && bench.holds == [false, true, true])

        // The chip ends it, and the Mac may sleep again.
        model.states.first?.end()
        #expect(!model.isAwake && model.states.isEmpty && bench.releases == 4)

        bench.refusesHold = true
        model.stayAwake(true)
        #expect(!model.isAwake && model.headline.isAlert && model.headline.title == "macOS did not allow that.")
    }

    @Test func theMicrophoneLockIsAStateLikeAnyOther() {
        let bench = Bench(), model = model(bench)
        model.lockMicrophone(true)
        model.lockMicrophone(true)
        #expect(model.isMicLocked && bench.microphone == [true] && model.states.map(\.title) == ["Mic lock"])
        model.states.first?.end()
        #expect(!model.isMicLocked && bench.microphone == [true, false])
        // Switching the module off ends what only lasts while Forcequitter looks after it.
        model.stayAwake(true)
        model.lockMicrophone(true)
        model.stop()
        #expect(!model.isAwake && !model.isMicLocked && bench.microphone.last == false)
    }

    @Test func ejectingSaysWhatWentAndWhatIsStillInUse() async {
        let bench = Bench(), model = model(bench)
        model.attention(true)
        #expect(model.volumes.map(\.name) == ["Backup", "T7"])
        bench.stuck = ["T7"]
        model.ejectAll()
        await settle { !model.isEjecting }
        #expect(model.volumes.map(\.name) == ["T7"] && model.headline.title == "T7 is still in use." && model.headline.isAlert)

        bench.stuck = []
        model.ejectAll()
        await settle { !model.isEjecting && model.volumes.isEmpty }
        #expect(model.headline.title == "T7 is out." && !model.headline.isAlert)
        // With nothing mounted there is nothing to do, and nothing is claimed.
        model.ejectAll()
        #expect(!model.isEjecting)
    }

    @Test func quietSleepPutsBackExactlyWhatItFound() async {
        let bench = Bench(), model = model(bench, isLive: true)
        let before = bench.power
        model.setQuiet(true)
        await settle { bench.powerCalls.count == 2 }
        #expect(model.isQuiet && model.states.map(\.title) == ["Quiet sleep"])
        // Every switch this Mac has is off now, per power source, and a switch it lacks was never touched.
        #expect(bench.power == [.battery: [.powernap: false, .tcpkeepalive: false], .charger: [.powernap: false, .tcpkeepalive: false, .womp: false]])
        #expect(Store<ToolSettings>(file: directory.appending(path: "tools.json")).load()?.powerBefore == before)

        // A new launch knows that quiet sleep is on and what to put back.
        let again = self.model(bench, isLive: true)
        #expect(again.isQuiet)
        again.setQuiet(false)
        await settle { bench.powerCalls.count == 4 }
        #expect(!again.isQuiet && bench.power == before)
        #expect(Store<ToolSettings>(file: directory.appending(path: "tools.json")).load()?.powerBefore == nil)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func quietSleepNeedsRootAndNeverPretends() async {
        let bench = Bench()
        let locked = model(bench, root: .off)
        locked.setQuiet(true)
        #expect(!locked.isQuiet && bench.powerCalls.isEmpty && locked.headline.title == "Quiet sleep needs root access.")

        // The helper stays silent: the switch goes back, and nothing is remembered as changed.
        bench.helperAnswers = false
        let model = model(bench)
        model.setQuiet(true)
        await settle { !model.isQuiet && model.headline.isAlert }
        #expect(!model.isQuiet && model.headline.title == "The helper did not answer." && model.states.isEmpty)
    }

    @Test func bluetoothGoesToSleepWithTheMacAndComesBackWithIt() {
        let bench = Bench(), model = model(bench)
        model.setGuardsBluetooth(true)
        #expect(model.guardsBluetooth)
        model.macWillSleep()
        model.macDidWake()
        #expect(bench.bluetoothSet == [false, true])
        // It was off already: it stays off after waking, the user wanted it that way.
        bench.bluetoothIsOn = false
        model.macWillSleep()
        model.macDidWake()
        #expect(bench.bluetoothSet == [false, true])

        // A macOS without the switch: the rule cannot be set, and the row says why.
        let without = Bench()
        without.hasBluetooth = false
        let other = self.model(without)
        other.setGuardsBluetooth(true)
        #expect(!other.guardsBluetooth)
    }

    @Test func appearanceAndCleanModeSayWhatStandsInTheirWay() async {
        let bench = Bench(), model = model(bench)
        model.setDark(true)
        await settle { bench.isDark }
        #expect(model.isDark && bench.isDark)
        bench.allowsDark = false
        model.setDark(false)
        await settle { model.headline.isAlert }
        #expect(model.isDark && model.headline.detail?.contains("Automation") == true)
        #expect(Appearance.script(dark: true) == #"tell application "System Events" to tell appearance preferences to set dark mode to true"#)

        // Without the permission, clean mode does not start and says what is missing.
        model.startCleaning()
        #expect(!model.isCleaning && model.headline.title == "Clean mode needs Accessibility.")
        // The way out: both Command keys, each with a bit of its own.
        #expect(CleanMode.wantsOut(0x100018) && !CleanMode.wantsOut(0x100008) && !CleanMode.wantsOut(0x100010) && !CleanMode.wantsOut(0))
    }

    @Test func thePaletteKeepsTheMacAwakeForAsLongAsItIsTold() throws {
        let bench = Bench(), model = model(bench)
        #expect(ToolsModel.minutes(in: "awake 45") == 45 && ToolsModel.minutes(in: "aw 2h") == 120 && ToolsModel.minutes(in: "Awake 90 min") == 90)
        #expect(ToolsModel.minutes(in: "awake 1 hour") == 60 && ToolsModel.minutes(in: "awake 24h") == 1440)
        for query in ["awake", "awake 0", "awake 25h", "a 45", "awake 45 days", "asleep 45", "45", "awake forty"] {
            #expect(ToolsModel.minutes(in: query) == nil, "\(query)")
        }
        let answer = try #require(model.commands(matching: "awake 120").first)
        #expect(answer.isAnswer && answer.title == "Keep awake for 2 hours")
        answer.run()
        #expect(model.isAwake && model.awakeUntil == bench.now.addingTimeInterval(7200))
        #expect(model.commands(matching: "awake 45").first?.title == "Keep awake for 45 minutes")

        // What the palette offers follows what is on.
        let titles = model.commands(matching: "").map(\.title)
        #expect(titles.contains("Let the Mac sleep again") && !titles.contains("Keep awake"))
        #expect(titles.contains("Eject all volumes") && titles.contains("Switch to dark appearance") && titles.contains("Lock the microphone"))
        bench.volumes = []
        #expect(!model.commands(matching: "").contains { $0.title == "Eject all volumes" })
        #expect(!model.isSearchable)
    }
}
