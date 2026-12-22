import ForcequitterKit
import Foundation
import SoundCore
import Testing
import TestSupport
import ToolsCore
@testable import Lockdown
@testable import LockdownCore
@testable import ModuleKit

/// Everything a lockdown would touch, written down instead of done.
@MainActor
private final class Bench {
    /// Speakers and two microphones, of which macOS listens through the first only.
    let desk = FakeSound(outputs: [SoundDevice(id: 1, uid: "speakers", name: "Speakers", volume: 0.4, isMuted: false, isDefault: true)],
                         inputs: [SoundDevice(id: 2, uid: "built-in", name: "Built-in Mic", volume: 0.8, isMuted: false, isDefault: true),
                                  SoundDevice(id: 3, uid: "headset", name: "Headset", volume: 0.6)])
    let panel = FakeDisplaySound(30)
    var log: [String] = []
    var isBlocked = false
    var wifi = true
    var bluetooth: Bool? = true
    /// What stands in front of the Bluetooth switch, and what the user says once macOS asks.
    var hurdle: BluetoothSwitch.Hurdle?
    var saysYes = true
    var questions = 0
    var needsBluetooth = false
    var helperAnswers = true
    /// What another program does to the block as soon as it is up.
    var holdsBlock = true
    var switchesWifi = true
    var isOwner = true
    var reasons: [String] = []
    var mounted: [String] = []
    /// One of them lies on a server.
    var share: String?
    /// Volumes that are in use.
    var held: Set<String> = []
    var boot = "first"
    var installed = ["vault"]
    /// Somebody unlocks the screen.
    var unlock: (@MainActor () -> Void)?

    var world: LockdownModel.World {
        LockdownModel.World(
            lockScreen: { self.log.append("lock") },
            onUnlock: { back in
                self.unlock = back
                return { self.unlock = nil }
            },
            system: desk, display: panel.sound, clearClipboard: { self.log.append("clear") },
            apps: { [LockApp(id: "chat", name: "Chat", path: "/Applications/Chat.app")] },
            app: { id in self.installed.contains(id) || id == "chat" ? LockApp(id: id, name: id.capitalized, path: "/Applications/\(id.capitalized).app") : nil },
            quit: { ids, byForce in self.log.append((byForce ? "force " : "quit ") + ids.joined(separator: ",")) },
            volumes: { self.mounted.map { Volume(url: URL(fileURLWithPath: "/Volumes/\($0)"), name: $0, isShare: $0 == self.share) } },
            eject: { volume in
                await MainActor.run {
                    guard !self.held.contains(volume.name) else { return false }
                    self.mounted.removeAll { $0 == volume.name }
                    self.log.append("eject \(volume.name)")
                    return true
                }
            },
            wifi: { await MainActor.run { self.wifi } },
            setWifi: { isOn, hasRoot in
                await MainActor.run {
                    self.log.append("wifi \(isOn ? "on" : "off")\(hasRoot ? "" : " without root")")
                    if self.switchesWifi { self.wifi = isOn }
                    return self.switchesWifi
                }
            },
            bluetooth: BluetoothSwitch(hurdle: { self.hurdle }, ask: {
                guard self.hurdle == .unasked else { return }
                self.questions += 1
                self.hurdle = self.saysYes ? nil : .refused
            }, isOn: { self.bluetooth }, set: { self.bluetooth = $0; self.log.append("bluetooth \($0 ? "on" : "off")") }),
            needsBluetooth: { self.needsBluetooth },
            helper: { call in
                await MainActor.run {
                    guard self.helperAnswers else { return nil }
                    switch call {
                    case .block: self.isBlocked = self.holdsBlock
                    case .unblock: self.isBlocked = false
                    case .wifi, .report: break
                    }
                    if call != .report { self.log.append("helper \(call)") }
                    return LockdownCall.Reply(shield: ShieldReport(isUp: self.isBlocked), wifi: self.wifi)
                }
            },
            boot: { self.boot },
            authenticate: { reason in
                self.reasons.append(reason)
                return self.isOwner
            }
        )
    }
}

@MainActor
@Suite(.serialized)
struct LockdownModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// A model on a bench, and what it says to whoever is there.
    @MainActor private final class Room {
        let bench: Bench, model: LockdownModel, context: ModuleContext, host: ModuleHost
        var said: [Headline] = []

        init(_ bench: Bench, root: RootAccess.State = .on, directory: URL, isLive: Bool = false) {
            self.bench = bench
            host = ModuleHost(root: root)
            context = ModuleContext(host: host, directory: directory, pulse: Pulse())
            model = LockdownModel(context: context, world: bench.world, isLive: isLive)
            host.onDismiss = { bench.log.append("dismiss") }
            host.onAnnounce = { [weak self] in self?.said.append($0) }
        }
    }

    private func room(_ bench: Bench = Bench(), root: RootAccess.State = .on, isLive: Bool = false) -> Room {
        Room(bench, root: root, directory: directory, isLive: isLive)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Seals off and waits until everything about it is done.
    private func seal(_ room: Room) async {
        room.model.seal()
        await room.host.finished()
    }

    // MARK: Locking down

    @Test func theScreenIsLockedFirstAndTheRestHappensBehindIt() {
        let room = room(), model = room.model, bench = room.bench
        model.lock()
        #expect(bench.log == ["dismiss", "lock", "clear"])
        // Every device, and not only the ones macOS uses: a call may listen through the headset.
        #expect(bench.desk.silent == ["speakers", "built-in", "headset"])
        #expect(room.said.isEmpty, "nobody is there to be told")
        #expect(model.summary.softly == "Lock, mute and clear")

        // Every step is a switch.
        bench.log = []
        model.set(.clearsClipboard, false)
        model.lock()
        #expect(bench.log == ["dismiss", "lock"] && model.summary.softly == "Lock and mute")
        model.set(.mutes, false)
        model.set(.locksScreen, false)
        bench.log = []
        model.lock()
        #expect(bench.log == ["dismiss"] && !model.does(.mutes) && model.summary.softly == "Does nothing yet")
    }

    @Test func whoeverComesBackIsToldWhatIsStillMutedAndCanUndoItThere() async throws {
        let room = room(), model = room.model, bench = room.bench, desk = bench.desk
        model.start()
        model.lock()
        #expect(model.states.map(\.title) == ["Microphones muted"] && desk.listenerCount > 0)
        #expect(room.context.notes.contains("Waits until the screen is unlocked"))
        bench.unlock?()
        #expect(room.said.map(\.title) == ["Sound and the microphones are still muted."] && room.said[0].offer?.title == "Unmute")
        #expect(bench.unlock == nil && !room.context.notes.contains("Waits until the screen is unlocked"), "said once")

        try #require(room.said[0].offer).run()
        #expect(desk.silent.isEmpty && desk.devices(.input).map(\.volume) == [0.8, 0.6] && model.states.isEmpty && desk.listenerCount == 0)

        // What was silent before stays silent, and what somebody turned on meanwhile is theirs.
        desk.happen(out: { $0[0].isMuted = true })
        model.lock()
        desk.happen(into: { $0[0].isMuted = false })
        await settle { model.settings.hush?.inputs.count == 1 }
        #expect(model.settings.hush == Hush(inputs: ["headset": 0.6]))
        bench.unlock?()
        #expect(room.said.last?.title == "The microphones are still muted.")
        desk.happen(into: { $0[1].volume = 0.3 })
        await settle { model.states.isEmpty }
        #expect(model.states.isEmpty && desk.listenerCount == 0 && desk.silent == ["speakers"], "the last one is open again: nothing is left to say")
    }

    @Test func aDisplayThatPlaysTheSoundIsTurnedDownAsWell() async {
        let room = room(isLive: true), model = room.model, bench = room.bench
        bench.desk.happen(out: { $0 = [SoundDevice(id: 9, name: "Wide Display", kind: .display, isDefault: true)] })
        model.lock()
        await settle { model.settings.hush?.displays.isEmpty == false }
        #expect(bench.panel.volume == 0 && model.settings.hush?.displays == ["Wide Display": 0.6])
        model.unmute()
        await settle { bench.panel.volume == 30 }
        #expect(bench.panel.volume == 30 && model.settings.hush == nil && bench.desk.silent.isEmpty)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func withoutTheLockItSaysAtOnceWhatItDid() {
        let room = room(), model = room.model
        model.set(.locksScreen, false)
        model.lock()
        #expect(room.said.map(\.title) == ["Sound and the microphones are still muted."] && room.bench.unlock == nil)
        model.unmute()
        model.set(.mutes, false)
        model.lock()
        #expect(room.said.last?.title == "Locked down, except the screen.")
    }

    @Test func appsOnTheListAreAskedToQuitAndEndedIfTheyStay() async {
        let room = room(), model = room.model, bench = room.bench
        model.attention(true)
        #expect(model.apps.map(\.name) == ["Chat"] && !model.quits(model.apps[0]))
        // One on the list is shown also while it is closed, ahead of the others. One that is no
        // longer on this Mac is not.
        for id in ["vault", "gone"] { model.setQuits(LockApp(id: id, name: "", path: ""), true) }
        model.setQuits(LockApp(id: "vault", name: "", path: ""), true)
        model.attention(true)
        #expect(model.apps.map(\.name) == ["Vault", "Chat"] && model.quits(model.apps[0]) && model.settings.quits == ["gone", "vault"])
        model.setQuits(LockApp(id: "gone", name: "", path: ""), false)
        model.lock()
        #expect(bench.log.contains("quit vault") && !bench.log.contains { $0.hasPrefix("force") } && model.summary.softly == "Lock, mute, clear and quit")
        #expect(!room.context.isClear, "the second pass is waiting")
        model.setQuits(model.apps[0], false)
        #expect(!model.quits(model.apps[0]))
        room.context.revoke()
    }

    @Test func bothMovesHaveKeysForEveryAppIfOneWantsThem() {
        let room = room(), model = room.model, book = room.host.shortcuts
        model.start()
        #expect(book.label(LockdownModel.lockKeys) == "⌃⌥⌘L" && book.entries.map(\.title) == ["Lock down", "Seal this Mac off"])
        #expect(book.label(LockdownModel.sealKeys) == nil, "cutting every network is nothing to press by accident")
        #expect(model.headline.detail == "⌃⌥⌘L locks it down from any app.")
        book.set(nil, for: LockdownModel.lockKeys)
        #expect(model.headline.detail == "Give it keys to do it from any app.")
        room.context.revoke()
        #expect(book.entries.isEmpty)
    }

    // MARK: Sealing off

    @Test func sealingOffCutsEverythingAndStaysUntilTheOwnerLiftsIt() async throws {
        let first = room(isLive: true), bench = first.bench
        bench.mounted = ["Field Drive"]
        await seal(first)
        #expect(bench.log.starts(with: ["dismiss", "lock", "clear"]), "the screen does not wait for the network")
        #expect(bench.log.filter { !$0.hasPrefix("eject") }.dropFirst(3) == ["helper block", "wifi off", "bluetooth off"] && bench.log.contains("eject Field Drive"))
        #expect(bench.isBlocked && !bench.wifi && bench.bluetooth == false && first.model.states.map(\.title) == ["Sealed off", "Microphones muted"])
        #expect(first.model.headline.title == "This Mac is sealed off." && first.said.isEmpty)
        bench.unlock?()
        #expect(first.said.map(\.title) == ["This Mac is sealed off."] && first.said[0].offer?.title == "Lift" && first.model.headline.offer == nil)

        // Switching the module off or starting the app again does not lift it.
        first.model.stop()
        let next = room(bench, isLive: true), model = next.model
        model.start()
        #expect(model.isSealed && bench.isBlocked && next.context.notes.contains("Looks whether the network is still blocked"))

        // Someone else at the keyboard gets nowhere.
        bench.isOwner = false
        model.states[0].end()
        await next.host.finished()
        #expect(model.isSealed && bench.isBlocked && next.said.last?.title == "Still sealed off." && bench.reasons == ["lift the lockdown"])

        bench.isOwner = true
        bench.log = []
        model.lift()
        await next.host.finished()
        #expect(bench.log == ["helper unblock", "wifi on", "bluetooth on"] && !bench.isBlocked && bench.wifi && bench.bluetooth == true && bench.desk.silent.isEmpty)
        #expect(next.said.last?.title == "The lockdown is lifted." && next.said.last?.detail == "Everything is back, except what was ejected.")
        #expect(model.states.isEmpty && !next.context.notes.contains("Looks whether the network is still blocked"))
        let saved = Store<LockdownSettings>(file: directory.appending(path: "lockdown.json")).load()
        #expect(saved != nil && saved?.seal == nil && saved?.hush == nil)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func onlyWhatWasOnComesBackAndOnlyWhatIsWantedIsCut() async {
        let room = room(), bench = room.bench, model = room.model
        (bench.wifi, bench.bluetooth, bench.mounted) = (false, false, ["Field Drive"])
        for step in [LockdownModel.Step.ejects, .blocksNetwork, .mutes] { model.set(step, false) }
        await seal(room)
        #expect(bench.log == ["dismiss", "lock", "clear"])
        // The page does not call sealed what is not.
        #expect(model.headline.title == "Sealed off, except the network." && !model.headline.isAlert && model.headline.detail == "Blocking every connection is switched off here.")
        bench.log = []
        model.lift()
        await room.host.finished()
        #expect(bench.log == ["helper unblock"] && !model.isSealed, "nothing was changed, so nothing is put back; to ask for the block to go is harmless")
    }

    @Test func withoutRootAccessItCutsWhatItCanAndOffersTheRest() async throws {
        let room = room(root: .off), bench = room.bench, model = room.model
        #expect(model.headline.offer?.title == "Unlock root access", "said before it counts")
        bench.mounted = ["Field Drive", "Backup"]
        bench.held = ["Backup"]
        await seal(room)
        #expect(!bench.isBlocked && !bench.wifi && bench.bluetooth == false && bench.log.contains("wifi off without root"))
        #expect(model.headline.title == "Sealed off, except wired networks and Backup." && model.headline.isAlert && model.headline.detail == "Blocking that takes root access.")

        // The lock is opened from right there, and the block goes up.
        room.host.onUnlock = { room.host.setRoot(true) }
        try #require(model.headline.offer).run()
        await settle { bench.isBlocked && model.settings.seal?.isBlocked == true }
        #expect(model.headline.title == "Sealed off, except Backup." && model.headline.detail == "Something still has files open there.")
    }

    @Test func aHelperThatKeepsSilentAndASwitchThatDoesNotMoveAreNamed() async throws {
        let silent = room()
        silent.bench.helperAnswers = false
        await seal(silent)
        #expect(silent.model.headline.title == "Sealed off, except wired networks." && silent.model.headline.offer?.title == "Block it")
        silent.bench.helperAnswers = true
        try #require(silent.model.headline.offer).run()
        await settle { silent.model.settings.seal?.isBlocked == true }
        #expect(silent.model.headline.title == "This Mac is sealed off." && silent.said.last?.title == "This Mac is sealed off.")

        let stubborn = room()
        stubborn.bench.switchesWifi = false
        await seal(stubborn)
        #expect(stubborn.model.headline.title == "Sealed off, except Wi-Fi." && stubborn.model.headline.detail == "It is on, and all of its traffic is blocked.")

        // A block that does not come down keeps the lockdown, and says the way out.
        silent.bench.helperAnswers = false
        silent.model.lift()
        await silent.host.finished()
        #expect(silent.model.isSealed && silent.said.last?.title == "The network block is still up." && silent.said.last?.detail?.contains("restart") == true)
    }

    @Test func aBlockThatFellIsPutUpAgainOrOwnedUpTo() async throws {
        let first = room(isLive: true), bench = first.bench
        await seal(first)

        // Another program loaded firewall rules of its own: the block goes up again without a word.
        bench.isBlocked = false
        first.model.attention(true)
        await settle { bench.isBlocked }
        #expect(bench.isBlocked && first.model.headline.title == "This Mac is sealed off.")

        // It will not hold: the page stops claiming it.
        (bench.isBlocked, bench.holdsBlock) = (false, false)
        first.model.attention(true)
        await settle { first.model.settings.seal?.isBlocked == false }
        #expect(first.model.headline.title == "Sealed off, except wired networks." && first.model.headline.detail == "The network block is not up.")

        // A restart is the way out should all else fail. It is left at that, and said.
        bench.holdsBlock = true
        try #require(first.model.headline.offer).run()
        await settle { bench.isBlocked && first.model.settings.seal?.isBlocked == true }
        (bench.isBlocked, bench.boot, bench.log) = (false, "second", [])
        let next = room(bench, isLive: true)
        next.model.start()
        await settle { next.model.settings.seal?.isBlocked == false }
        #expect(!bench.isBlocked && !bench.log.contains("helper block") && next.model.isSealed)
        #expect(next.said.last?.detail == "The restart took the network block down." && next.said.last?.offer?.title == "Block it")
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func anAppThatDiedInBetweenLeavesNoBlockNobodyKnowsOf() async {
        // What was on record when the app went away: the seal, and the block it was about to put up.
        let store = Store<LockdownSettings>(file: directory.appending(path: "lockdown.json"))
        var settings = LockdownSettings()
        settings.seal = Seal(isBlocked: true, boot: "first")
        try? store.save(settings)
        let late = Bench()
        late.isBlocked = true
        let room = room(late, isLive: true)
        room.model.start()
        #expect(room.model.isSealed && room.model.headline.title == "This Mac is sealed off.")
        room.model.lift()
        await room.host.finished()
        #expect(!late.isBlocked && !room.model.isSealed)

        // Even if the record says that no block is up, one that is goes with it.
        settings.seal = Seal(boot: "first")
        try? store.save(settings)
        late.isBlocked = true
        let next = self.room(late, isLive: true)
        next.model.lift()
        await next.host.finished()
        #expect(!late.isBlocked && !next.model.isSealed)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aLockdownIsNotLiftedPastARootAccessThatIsOff() async throws {
        let room = room(), bench = room.bench, model = room.model
        await seal(room)
        room.host.setRoot(false)
        bench.helperAnswers = false
        model.lift()
        await room.host.finished()
        #expect(model.isSealed && room.said.last?.detail == "Lifting it takes root access." && room.said.last?.offer?.title == "Unlock root access")
        room.host.onUnlock = {
            bench.helperAnswers = true
            room.host.setRoot(true)
        }
        try #require(room.said.last?.offer).run()
        await settle { !model.isSealed }
        #expect(!model.isSealed && !bench.isBlocked)
    }

    @Test func wifiThatWasSwitchedOnByHandIsNotCalledOff() async {
        let room = room(root: .off), bench = room.bench, model = room.model
        bench.helperAnswers = false
        await seal(room)
        #expect(model.headline.title == "Sealed off, except wired networks.")
        bench.wifi = true
        model.attention(true)
        await settle { model.headline.title == "Sealed off, except the network." }
        #expect(model.headline.title == "Sealed off, except the network.")
        bench.wifi = false
        model.attention(true)
        await settle { model.headline.title == "Sealed off, except wired networks." }
        #expect(model.headline.title == "Sealed off, except wired networks.")
    }

    @Test func aShareThatIsStillThereIsNoGapOnceTheNetworkIsCut() async {
        let sealed = room()
        (sealed.bench.mounted, sealed.bench.share, sealed.bench.held) = (["Team Share"], "Team Share", ["Team Share"])
        await seal(sealed)
        #expect(sealed.model.headline.title == "This Mac is sealed off." && sealed.model.settings.seal?.stuck == [])
        // Without the block it still is one.
        let open = room(root: .off)
        (open.bench.mounted, open.bench.share, open.bench.held) = (["Team Share"], "Team Share", ["Team Share"])
        await seal(open)
        #expect(open.model.headline.title == "Sealed off, except wired networks and Team Share.")
    }

    @Test func bluetoothStaysOnWhereItCarriesTheOnlyKeyboard() async {
        let room = room()
        room.bench.needsBluetooth = true
        await seal(room)
        #expect(room.bench.bluetooth == true && !room.model.does(.switchesBluetoothOff), "or nobody could type the password any more")

        let without = self.room({ let bench = Bench(); bench.hurdle = .missing; return bench }())
        await seal(without)
        #expect(!without.model.does(.switchesBluetoothOff) && !without.bench.log.contains { $0.hasPrefix("bluetooth") })
    }

    @Test func macOSAsksAboutBluetoothWhileSomebodyIsLookingAndNeverBehindTheLockedScreen() async {
        let sealed = room()
        sealed.bench.hurdle = .unasked
        await seal(sealed)
        #expect(sealed.bench.questions == 0 && !sealed.bench.log.contains { $0.hasPrefix("bluetooth") })
        #expect(sealed.bench.isBlocked && !sealed.bench.wifi, "and nothing else waits for it")

        // The switch on the page is the place to be asked.
        let open = room(), model = open.model
        open.bench.hurdle = .unasked
        model.attention(true)
        #expect(!model.does(.switchesBluetoothOff) && open.bench.questions == 0)
        model.set(.switchesBluetoothOff, true)
        await settle { model.does(.switchesBluetoothOff) }
        #expect(model.does(.switchesBluetoothOff) && open.bench.questions == 1 && open.said.isEmpty)

        // A no is taken as one. Whoever tries again learns where it can be changed.
        let refused = room()
        (refused.bench.hurdle, refused.bench.saysYes) = (.unasked, false)
        for attempt in 1...2 {
            refused.model.set(.switchesBluetoothOff, true)
            await settle { refused.said.count == attempt }
        }
        #expect(refused.bench.questions == 1 && !refused.model.does(.switchesBluetoothOff))
        #expect(refused.said.map(\.offer?.title) == ["Open that setting", "Open that setting"])
    }

    @Test func aRecordFromAnEarlierVersionIsStillRead() throws {
        let old = #"{"locksScreen":true,"mutes":false,"clearsClipboard":true,"quits":["vault"],"blocksNetwork":true,"switchesWifiOff":true,"switchesBluetoothOff":true,"ejects":false,"seal":{"isBlocked":true,"wifiWasOn":true,"bluetoothWasOn":false}}"#
        let settings = try JSONDecoder().decode(LockdownSettings.self, from: Data(old.utf8))
        #expect(!settings.mutes && settings.quits == ["vault"] && settings.seal == Seal(isBlocked: true, wifiWasOn: true))
    }

    @Test func thePaletteLocksSealsAndLifts() async throws {
        let room = room(), model = room.model
        #expect(model.commands(matching: "").map(\.title) == ["Lock down now", "Seal this Mac off"] && model.commands(matching: "")[0].detail == "Lock, mute and clear")
        try #require(model.commands(matching: "").last).run()
        await room.host.finished()
        #expect(model.commands(matching: "").map(\.title) == ["Lock down now", "Lift the lockdown"] && !model.isSearchable)
        try #require(model.commands(matching: "").last).run()
        await room.host.finished()
        #expect(!model.isSealed)
    }
}
