import ForcequitterKit
import Foundation
import Testing
@testable import ModuleKit
@testable import Tools
@testable import ToolsCore

/// Everything the tools would touch, written down instead of done.
@MainActor
private final class Bench {
    /// What is held right now: nothing, the Mac, or the display as well.
    var held: Bool?
    var refusesHold = false
    var running: [Companion] = []
    /// Who is told when a process ends.
    var endings: [pid_t: @MainActor () -> Void] = [:]
    var covers = 0
    var volumes = ["Backup", "Field Drive"]
    /// Who keeps a volume from being ejected.
    var users: [String: [Patron]] = [:]
    var asked: [String] = []
    var isDark = false
    var allowsDark = true
    var power: PowerProfile = [.battery: [.powernap: false, .tcpkeepalive: true], .charger: [.powernap: true, .tcpkeepalive: true, .womp: true]]
    var powerCalls = 0
    /// The helper stops answering after this many calls.
    var helperLasts = Int.max
    var bluetoothIsOn: Bool? = true
    var bluetoothSet: [Bool] = []
    /// What stands in front of the Bluetooth switch, and what the user says once macOS asks.
    var hurdle: BluetoothSwitch.Hurdle?
    var saysYes = true
    var canTakeKeys = false
    var keysAreSecret = false
    var opened: [String] = []
    /// Something about the volumes or the appearance changed.
    var changed: (@MainActor () -> Void)?
    var now = Date(timeIntervalSince1970: 1_797_775_200)

    var world: ToolsModel.World {
        ToolsModel.World(
            hold: { display in
                self.held = self.refusesHold ? nil : display
                return !self.refusesHold
            },
            release: { self.held = nil },
            hasLid: true,
            companions: { self.running },
            onEnd: { pid, back in
                self.endings[pid] = back
                return { self.endings[pid] = nil }
            },
            cover: {
                self.covers += 1
                return { self.covers -= 1 }
            },
            volumes: { self.volumes.map { Volume(url: URL(fileURLWithPath: "/Volumes/\($0)"), name: $0) } },
            eject: { volume in
                await MainActor.run {
                    guard self.users[volume.name] == nil else { return false }
                    self.volumes.removeAll { $0 == volume.name }
                    return true
                }
            },
            users: { self.users[$0.name] ?? [] },
            quit: { self.asked.append($0.name) },
            isDark: { self.isDark },
            setDark: { isDark in
                await MainActor.run {
                    guard self.allowsDark else { return false }
                    self.isDark = isDark
                    return true
                }
            },
            watch: { back in
                self.changed = back
                return { self.changed = nil }
            },
            power: { await MainActor.run { self.power } },
            setPower: { source, switches in
                await MainActor.run {
                    self.powerCalls += 1
                    guard self.powerCalls <= self.helperLasts else { return false }
                    self.power[source]?.merge(switches) { $1 }
                    return true
                }
            },
            bluetooth: BluetoothSwitch(hurdle: { self.hurdle }, ask: {
                guard self.hurdle == .unasked else { return }
                self.asked.append("Bluetooth")
                self.hurdle = self.saysYes ? nil : .refused
            }, isOn: { self.bluetoothIsOn }, set: { self.bluetoothSet.append($0); self.bluetoothIsOn = $0 }),
            canTakeKeys: { self.canTakeKeys },
            askForKeys: { self.asked.append("Accessibility") },
            keysAreSecret: { self.keysAreSecret },
            openSettings: { self.opened.append($0) },
            now: { self.now }
        )
    }
}

@MainActor
@Suite(.serialized)
struct ToolsModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// A model on a bench, and what it says to whoever is there.
    @MainActor private final class Room {
        let bench: Bench, model: ToolsModel, host: ModuleHost
        var said: [Headline] = []

        init(_ bench: Bench, root: RootAccess.State, directory: URL, isLive: Bool) {
            self.bench = bench
            host = ModuleHost(root: root)
            model = ToolsModel(context: ModuleContext(host: host, directory: directory, pulse: Pulse()), world: bench.world, isLive: isLive, userName: "Ada")
            host.onAnnounce = { [weak self] in self?.said.append($0) }
        }
    }

    private func room(_ bench: Bench = Bench(), root: RootAccess.State = .on, isLive: Bool = false) -> Room {
        Room(bench, root: root, directory: directory, isLive: isLive)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private var stored: ToolSettings? { Store<ToolSettings>(file: directory.appending(path: "tools.json")).load() }

    // MARK: Keep awake

    @Test func keepingAwakeHoldsOneAssertionAndSaysUntilWhen() {
        let room = room(), model = room.model, bench = room.bench
        #expect(model.headline.title == "What do you need, Ada?" && model.states.isEmpty)

        let end = bench.now.addingTimeInterval(5400)
        model.stayAwake(minutes: 90)
        #expect(model.span == .minutes(90, until: end) && bench.held == false)
        #expect(model.states.map(\.title) == ["Awake until " + end.formatted(date: .omitted, time: .shortened)])

        // The display is to stay on as well: another kind of assertion, for the time that is left.
        model.setKeepsDisplay(true)
        #expect(bench.held == true && model.span == .minutes(90, until: end))
        model.stayAwake()
        #expect(model.span == .forever && model.states.map(\.title) == ["Awake"] && bench.held == true)

        // The chip ends it, and the Mac may sleep again. The user has just done that: no message.
        model.states.first?.end()
        #expect(!model.isAwake && model.states.isEmpty && bench.held == nil && room.said.isEmpty)

        bench.refusesHold = true
        model.stayAwake()
        #expect(!model.isAwake && room.said.last?.isAlert == true && room.said.last?.title == "macOS did not allow that.")
    }

    @Test func itStaysAwakeForAsLongAsACommandRunsOrAnAppIsOpen() {
        let room = room(), model = room.model, bench = room.bench
        let copy = Companion(id: 70, name: "rsync", path: "", since: bench.now.addingTimeInterval(-700), place: "Terminal")
        let app = Companion(id: 71, name: "Film Room", path: "/Applications/Film Room.app")
        bench.running = [copy, app]
        #expect(copy.note(at: bench.now) == "Terminal, for 11 min" && app.note(at: bench.now).isEmpty)

        // The list is read when it unfolds, and folds with the page and with a choice.
        model.toggleCompanions()
        #expect(model.companions == [copy, app])
        model.attention(false)
        #expect(model.companions == nil)
        model.toggleCompanions()
        model.stayAwake(with: copy)
        #expect(model.companions == nil && bench.held == false && model.states.map(\.title) == ["Awake for rsync"])
        #expect(Array(bench.endings.keys) == [70])

        // Another choice stops waiting for the first one.
        model.stayAwake(with: app)
        #expect(Array(bench.endings.keys) == [71])
        bench.endings[71]?()
        #expect(!model.isAwake && bench.held == nil && bench.endings.isEmpty)
        #expect(room.said.last?.title == "Film Room has quit." && room.said.last?.detail == "This Mac may sleep again.")

        model.stayAwake(with: copy)
        bench.now += 60
        bench.endings[70]?()
        #expect(room.said.last?.title == "rsync is done." && room.said.last?.detail == "After 12 min. This Mac may sleep again.")
    }

    @Test func switchingTheModuleOffEndsWhatOnlyLastsWithIt() {
        let room = room(), model = room.model, bench = room.bench
        model.stayAwake()
        model.present(true)
        model.stop()
        #expect(!model.isAwake && !model.isPresenting && model.states.isEmpty && bench.held == nil && bench.covers == 0)
    }

    // MARK: Presenting

    @Test func presentingCoversTheDesktopAndKeepsTheDisplayOn() {
        let room = room(), model = room.model, bench = room.bench
        model.stayAwake()
        model.present(true)
        #expect(bench.covers == 1 && bench.held == true && model.states.map(\.title) == ["Awake", "Presenting"])
        // Notifications are up to macOS: it says so and leads there, and does not claim them.
        #expect(room.said.last?.title == "The desktop is covered." && room.said.last?.detail == "Notifications are a setting of macOS.")
        room.said.last?.offer?.run()
        #expect(bench.opened == ["com.apple.Notifications-Settings.extension"])

        // Each of the two lasts on its own, and what is held follows.
        model.states.last?.end()
        #expect(bench.covers == 0 && bench.held == false)
        model.present(true)
        model.letSleep()
        #expect(bench.covers == 1 && bench.held == true)
        model.present(false)
        model.present(false)
        #expect(bench.covers == 0 && bench.held == nil)
    }

    // MARK: Volumes

    @Test func ejectingSaysWhatWentAndWhoStandsInTheWay() async {
        let room = room(), model = room.model, bench = room.bench
        model.attention(true)
        #expect(model.volumes.map(\.name) == ["Backup", "Field Drive"])
        let viewer = Patron(id: 84, name: "Preview", path: "/System/Applications/Preview.app")
        bench.users = ["Field Drive": [viewer, Patron(id: 85, name: "Finder", path: "/System/Library/CoreServices/Finder.app"), Patron(id: 86, name: "rsync", path: "/usr/bin/rsync")]]
        model.ejectAll()
        await settle { !room.said.isEmpty }
        #expect(model.volumes.map(\.name) == ["Field Drive"])
        #expect(room.said.last?.title == "Field Drive is still in use." && room.said.last?.detail == "Preview, Finder and rsync have files open there.")

        // Only the app can be asked to quit. As soon as it has, the volume goes as well.
        #expect(room.said.last?.offer?.title == "Quit Preview")
        room.said.last?.offer?.run()
        #expect(bench.asked == ["Preview"] && Array(bench.endings.keys) == [84] && model.volumes.count == 1)
        bench.users = [:]
        bench.endings[84]?()
        await settle { model.volumes.isEmpty && room.said.count == 2 }
        #expect(room.said.last?.title == "Field Drive is ejected." && room.said.last?.isAlert == false && bench.endings.isEmpty)
        model.ejectAll()
        #expect(room.said.last?.title == "There is nothing to eject.")
    }

    @Test func aVolumeSomebodyUnseenHoldsIsNotBlamedOnAnybody() async {
        let room = room(), model = room.model, bench = room.bench
        bench.users = ["Backup": [], "Field Drive": []]
        model.ejectAll()
        await settle { !room.said.isEmpty }
        #expect(room.said.last?.title == "Backup and Field Drive are still in use." && room.said.last?.detail == "Something has files open there." && room.said.last?.offer == nil)

        // A volume that comes or goes while the page is open is seen without looking for it.
        model.attention(true)
        bench.volumes = ["Team Share"]
        bench.isDark = true
        bench.changed?()
        #expect(model.volumes.map(\.name) == ["Team Share"] && model.isDark)
        model.attention(false)
        #expect(bench.changed == nil)
    }

    // MARK: Sleep

    @Test func quietSleepPutsBackExactlyWhatItFound() async {
        let first = room(isLive: true), bench = first.bench, before = bench.power
        first.model.setQuiet(true)
        await first.host.finished()
        #expect(first.model.isQuiet && first.model.states.map(\.title) == ["Quiet sleep"] && first.model.states.allSatisfy(\.isLasting))
        // Every switch this Mac has is off now, per power source, and a switch it lacks was never touched.
        #expect(bench.power == [.battery: [.powernap: false, .tcpkeepalive: false], .charger: [.powernap: false, .tcpkeepalive: false, .womp: false]])
        #expect(stored?.powerBefore == before)

        // A new launch knows that quiet sleep is on and what to put back.
        let again = room(bench, isLive: true)
        #expect(again.model.isQuiet)
        again.model.setQuiet(false)
        await again.host.finished()
        #expect(!again.model.isQuiet && bench.power == before && stored?.powerBefore == nil && again.said.isEmpty)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func quietSleepFollowsWhatIsSetElsewhere() async {
        let room = room(isLive: true), model = room.model, bench = room.bench, before = bench.power
        model.setQuiet(true)
        await room.host.finished()
        // Somebody allows waking over the network again: it is not quiet any more, and says so.
        bench.power[.charger]?[.womp] = true
        model.attention(true)
        await settle { !model.isQuiet }
        #expect(!model.isQuiet && model.states.isEmpty)
        // A second round still knows what the first one has switched off.
        model.setQuiet(true)
        await room.host.finished()
        #expect(model.isQuiet && stored?.powerBefore == before)
        model.setQuiet(false)
        await room.host.finished()
        #expect(bench.power == before)

        // Switched off by hand, without a record: the end of it is the way a Mac comes.
        bench.power = before.silenced
        model.attention(true)
        await settle { model.isQuiet }
        #expect(model.isQuiet && stored?.powerBefore == nil)
        model.setQuiet(false)
        await room.host.finished()
        #expect(bench.power == [.battery: [.powernap: true, .tcpkeepalive: true], .charger: [.powernap: true, .tcpkeepalive: true, .womp: true]])
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func quietSleepNeedsRootAndNeverPretends() async {
        let locked = room(root: .off)
        locked.model.setQuiet(true)
        #expect(!locked.model.isQuiet && locked.bench.powerCalls == 0 && locked.said.last?.title == "Quiet sleep takes root access.")
        // The way to it stands right there, and what was asked for is done on the way.
        locked.host.onUnlock = { [weak host = locked.host] in host?.setRoot(true) }
        locked.said.last?.offer?.run()
        await locked.host.finished()
        #expect(locked.model.isQuiet)

        // The helper falls silent in between: the first half goes back as far as it can be told,
        // and the switch shows how things really stand.
        let room = room(isLive: true), bench = room.bench
        bench.helperLasts = 1
        room.model.setQuiet(true)
        await room.host.finished()
        #expect(!room.model.isQuiet && room.said.last?.title == "This Mac sleeps as before." && room.said.last?.isAlert == true)
        #expect(stored?.powerBefore == nil && room.model.states.isEmpty)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func bluetoothGoesToSleepWithTheMacAndComesBackWithIt() async {
        let first = room(isLive: true), bench = first.bench
        first.model.setGuardsBluetooth(true)
        await settle { first.model.guardsBluetooth }
        #expect(first.model.guardsBluetooth && bench.asked.isEmpty)
        first.model.macWillSleep()
        first.model.macDidWake()
        #expect(bench.bluetoothSet == [false, true] && stored?.owesBluetooth == nil)
        // It was off already: it stays off after waking, the user wanted it that way.
        bench.bluetoothIsOn = false
        first.model.macWillSleep()
        first.model.macDidWake()
        #expect(bench.bluetoothSet == [false, true])

        // The battery ran empty in the night: the next launch switches it on again, once.
        bench.bluetoothIsOn = true
        first.model.macWillSleep()
        #expect(bench.bluetoothIsOn == false && stored?.owesBluetooth == true)
        let next = room(bench, isLive: true)
        next.model.start()
        #expect(bench.bluetoothIsOn == true && stored?.owesBluetooth == nil)
        next.model.stop()

        // The user has taken the permission back since: the rule does not pretend to hold.
        bench.hurdle = .refused
        #expect(stored?.guardsBluetooth == true && !room(bench, isLive: true).model.guardsBluetooth)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func macOSAsksAboutBluetoothWhenTheSwitchIsFlippedAndNotAtNight() async {
        let room = room(), model = room.model, bench = room.bench
        (bench.hurdle, bench.saysYes) = (.unasked, false)
        model.attention(true)
        #expect(model.bluetoothHurdle == .unasked && bench.asked.isEmpty)
        model.setGuardsBluetooth(true)
        await settle { !room.said.isEmpty }
        #expect(bench.asked == ["Bluetooth"] && !model.guardsBluetooth && room.said.last?.offer?.title == "Open that setting")

        (bench.hurdle, bench.saysYes) = (.unasked, true)
        model.setGuardsBluetooth(true)
        await settle { model.guardsBluetooth }
        #expect(model.guardsBluetooth && model.bluetoothHurdle == nil && room.said.count == 1)
        model.setGuardsBluetooth(false)

        // A macOS without the switch: the rule cannot be set, and the row says why.
        bench.hurdle = .missing
        model.setGuardsBluetooth(true)
        #expect(!model.guardsBluetooth && bench.asked == ["Bluetooth", "Bluetooth"])
        model.attention(false)
    }

    // MARK: Appearance and clean mode

    @Test func appearanceSaysWhatStandsInItsWay() async {
        let room = room(), model = room.model, bench = room.bench
        model.setDark(true)
        await settle { bench.isDark }
        #expect(model.isDark && bench.isDark && room.said.isEmpty)
        bench.allowsDark = false
        model.setDark(false)
        await settle { !room.said.isEmpty }
        #expect(model.isDark && room.said.last?.isAlert == true)
        room.said.last?.offer?.run()
        #expect(bench.opened == ["com.apple.preference.security?Privacy_Automation"])
        #expect(Appearance.script(dark: true) == #"tell application "System Events" to tell appearance preferences to set dark mode to true"#)
    }

    @Test func cleanModeOnlyStartsIfItGetsEveryKey() {
        let room = room(), model = room.model, bench = room.bench
        model.startCleaning()
        #expect(!model.isCleaning && bench.asked == ["Accessibility"] && room.said.last?.title == "Clean mode needs Accessibility.")
        // While a password is typed, macOS hands the keys to nobody: they would go into that field.
        bench.canTakeKeys = true
        bench.keysAreSecret = true
        model.startCleaning()
        #expect(!model.isCleaning && room.said.last?.title == "A password field has the keys.")
    }

    @Test func onlyBothCommandKeysAloneOpenCleanMode() {
        // Each Command key has a bit of its own, below the one that says "a Command key".
        let left: UInt64 = 0x100008, right: UInt64 = 0x100010, both: UInt64 = 0x100018
        var grip = CleanMode.Grip()
        grip.modifiers(left)
        #expect(grip.left && !grip.right && !grip.isHeld)
        grip.modifiers(both)
        #expect(grip.isHeld)
        grip.modifiers(right)
        #expect(!grip.isHeld)

        // A cloth presses other keys as well. Then it takes letting go of both.
        grip.modifiers(both)
        grip.otherKey()
        #expect(!grip.isHeld && grip.left && grip.right)
        grip.modifiers(left)
        grip.modifiers(both)
        #expect(!grip.isHeld)
        grip.modifiers(0)
        grip.modifiers(both)
        #expect(grip.isHeld)
        // A key that came and went before does not count.
        grip.modifiers(0)
        grip.otherKey()
        grip.modifiers(both)
        #expect(grip.isHeld)
    }

    // MARK: Palette

    @Test func thePaletteReadsHowLongFromWhatIsTyped() throws {
        let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 15)))
        for (query, minutes) in [("awake 45", 45), ("aw 2h", 120), ("Awake 90 min", 90), ("awake for 1 hour", 60), ("awake 24h", 1440),
                                 // A time of day is the next one, tomorrow if today's has passed.
                                 ("awake 17:30", 150), ("awake until 17:30", 150), ("awake until 5pm", 120), ("awake 5:30 pm", 150), ("awake 14:00", 1380), ("awake 12 am", 540)] {
            #expect(ToolsModel.minutes(in: query, now: now) == minutes, "\(query)")
        }
        for query in ["awake", "awake 0", "awake 25h", "a 45", "awake 45 days", "asleep 45", "45", "awake forty", "awake until", "awake until 5", "awake 24:00", "awake 9:5", "awake 13pm", "awake 7:60"] {
            #expect(ToolsModel.minutes(in: query, now: now) == nil, "\(query)")
        }
        #expect(ToolsModel.companion(in: "awake while film room") == "film room" && ToolsModel.companion(in: "awake rsync") == "rsync")
        #expect(ToolsModel.companion(in: "awake 45") == nil && ToolsModel.companion(in: "awake x") == nil && ToolsModel.companion(in: "rsync") == nil)
    }

    @Test func thePaletteOffersWhatMakesSenseRightNow() throws {
        let room = room(), model = room.model, bench = room.bench
        let answer = try #require(model.commands(matching: "awake 120").first)
        #expect(answer.isAnswer && answer.title == "Keep awake for 2 h")
        answer.run()
        #expect(model.span == .minutes(120, until: bench.now.addingTimeInterval(7200)))

        bench.running = [Companion(id: 70, name: "rsync", path: "", since: bench.now.addingTimeInterval(-700), place: "Terminal"),
                         Companion(id: 71, name: "Film Room", path: "/Applications/Film Room.app")]
        let film = try #require(model.commands(matching: "awake film").first)
        #expect(film.isAnswer && film.title == "Keep awake until Film Room quits")
        film.run()
        #expect(model.span == .companion(bench.running[1]))
        #expect(model.commands(matching: "awake rsync").first?.title == "Keep awake until rsync is done")

        // What the palette offers follows what is on.
        let titles = model.commands(matching: "").map(\.title)
        #expect(titles.contains("Let the Mac sleep again") && !titles.contains("Keep awake"))
        #expect(titles.contains("Eject all volumes") && titles.contains("Eject Backup") && titles.contains("Switch to dark appearance") && titles.contains("Start presenting"))
        bench.volumes = ["Backup"]
        #expect(!model.commands(matching: "").contains { $0.title == "Eject Backup" }, "the same as all of them")
        bench.volumes = []
        #expect(!model.commands(matching: "").contains { $0.title.hasPrefix("Eject") })
        #expect(!model.isSearchable)
    }

    @Test func everyToolHasAShortcutToChooseAndNoneToBeginWith() {
        let room = room()
        room.model.start()
        let entries = room.host.shortcuts.entries
        #expect(Set(entries.map(\.id)) == ["tools.awake", "tools.present", "tools.clean", "tools.eject", "tools.dark"])
        #expect(entries.allSatisfy { $0.shortcut == nil })
        room.model.stop()
    }
}
