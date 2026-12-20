import ForcequitterKit
import Foundation
import Testing
@testable import Lockdown
@testable import LockdownCore
@testable import ModuleKit

/// Everything a lockdown would touch, written down instead of done.
@MainActor
private final class Bench {
    var log: [String] = []
    var isBlocked = false
    var wifi = true
    var bluetooth: Bool? = true
    var hasBluetooth = true
    var helperAnswers = true
    var isOwner = true
    var reasons: [String] = []

    var world: LockdownModel.World {
        LockdownModel.World(
            lockScreen: { self.log.append("lock") }, mute: { self.log.append("mute") }, clearClipboard: { self.log.append("clear") },
            apps: { [LockApp(id: "chat", name: "Chat", path: "/Applications/Chat.app"), LockApp(id: "vault", name: "Vault", path: "/Applications/Vault.app")] },
            quit: { ids, byForce in self.log.append((byForce ? "force " : "quit ") + ids.joined(separator: ",")) },
            eject: { self.log.append("eject") },
            bluetooth: (hasBluetooth, { self.bluetooth }, { self.bluetooth = $0; self.log.append("bluetooth \($0 ? "on" : "off")") }),
            helper: { call in
                await MainActor.run {
                    guard self.helperAnswers else { return nil }
                    switch call {
                    case .block: self.isBlocked = true
                    case .unblock: self.isBlocked = false
                    case .wifi(let isOn): self.wifi = isOn
                    case .report: break
                    }
                    self.log.append("helper \(call)")
                    return LockdownCall.Reply(shield: ShieldReport(isUp: self.isBlocked), wifi: self.wifi)
                }
            },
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

    private func model(_ bench: Bench, root: RootAccess.State = .on, isLive: Bool = false) -> (LockdownModel, ModuleContext, ModuleHost) {
        let host = ModuleHost(root: root)
        host.onDismiss = { bench.log.append("dismiss") }
        let context = ModuleContext(host: host, directory: directory, pulse: Pulse())
        return (LockdownModel(context: context, world: bench.world, isLive: isLive), context, host)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func aLockdownClearsMutesAndLocksWithTheLockLast() {
        let bench = Bench(), (model, context, _) = model(bench)
        model.lock()
        #expect(bench.log == ["clear", "mute", "dismiss", "lock"] && context.isClear)

        // Every step is a switch.
        bench.log = []
        model.set(.mutes, false)
        model.set(.clearsClipboard, false)
        model.lock()
        #expect(bench.log == ["dismiss", "lock"] && !model.does(.mutes))
        model.set(.locksScreen, false)
        bench.log = []
        model.lock()
        #expect(bench.log == ["dismiss"])
    }

    @Test func appsOnTheListAreAskedToQuitAndEndedIfTheyStay() async {
        let bench = Bench(), (model, context, _) = model(bench)
        model.attention(true)
        #expect(model.apps.map(\.name) == ["Chat", "Vault"] && !model.quits(model.apps[0]))
        model.setQuits(model.apps[1], true)
        model.setQuits(model.apps[1], true)
        model.lock()
        #expect(bench.log.contains("quit vault") && !bench.log.contains { $0.hasPrefix("force") })
        #expect(!context.isClear, "the second pass is waiting")
        model.setQuits(model.apps[1], false)
        #expect(!model.quits(model.apps[1]))
        context.revoke()
    }

    @Test func sealingOffCutsEverythingAndStaysUntilTheOwnerLiftsIt() async {
        let bench = Bench(), (model, _, _) = model(bench, isLive: true)
        model.seal()
        await settle { model.isSealed && bench.log.contains("lock") }
        #expect(bench.log == ["helper block", "helper report", "helper wifi(false)", "bluetooth off", "eject", "clear", "mute", "dismiss", "lock"])
        #expect(bench.isBlocked && !bench.wifi && bench.bluetooth == false && model.states.map(\.title) == ["Sealed off"])
        #expect(model.headline.title == "This Mac is sealed off.")

        // Switching the module off or starting the app again does not lift it.
        model.stop()
        let (next, _, _) = self.model(bench, isLive: true)
        #expect(next.isSealed && bench.isBlocked)

        // Someone else at the keyboard gets nowhere.
        bench.isOwner = false
        next.states[0].end()
        await settle { next.notice != nil }
        #expect(next.isSealed && bench.isBlocked && next.headline.title == "Still sealed off." && bench.reasons == ["lift the lockdown"])

        bench.isOwner = true
        bench.log = []
        next.lift()
        await settle { !next.isSealed }
        #expect(bench.log == ["helper unblock", "helper wifi(true)", "bluetooth on"] && !bench.isBlocked && bench.wifi && bench.bluetooth == true)
        #expect(next.headline.title == "The lockdown is lifted." && next.states.isEmpty)
        #expect(Store<LockdownSettings>(file: directory.appending(path: "lockdown.json")).load()?.seal == nil)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func onlyWhatWasOnComesBackAndOnlyWhatIsWantedIsCut() async {
        let bench = Bench(), (model, _, _) = model(bench)
        bench.wifi = false
        bench.bluetooth = false
        model.set(.ejects, false)
        model.set(.blocksNetwork, false)
        model.seal()
        await settle { model.isSealed }
        #expect(!bench.log.contains("helper block") && !bench.log.contains("eject") && !bench.log.contains("bluetooth off") && !bench.log.contains("helper wifi(false)"))
        bench.log = []
        model.lift()
        await settle { !model.isSealed }
        #expect(bench.log.isEmpty, "nothing was changed, so nothing is put back")
    }

    @Test func halfALockdownSaysWhatIsMissing() async {
        // No root access: the network stays up, everything else still happens.
        let bench = Bench(), (model, _, _) = model(bench, root: .off)
        model.seal()
        await settle { model.isSealed && bench.log.contains("lock") }
        #expect(!bench.isBlocked && bench.wifi && bench.bluetooth == false && bench.log.contains("eject"))
        #expect(model.headline == Headline(title: "Sealed off, except the network block and Wi-Fi.", detail: "That takes root access, which is off.", isAlert: true))

        // The helper is silent.
        let silent = Bench(), (other, _, _) = self.model(silent)
        silent.helperAnswers = false
        other.seal()
        await settle { other.isSealed }
        #expect(other.headline.title == "Sealed off, except the network block." && other.headline.detail == "The helper did not confirm it.")

        // A block that does not come down keeps the lockdown, and says the way out.
        let stuck = Bench(), (last, _, _) = self.model(stuck)
        last.seal()
        await settle { last.isSealed }
        stuck.helperAnswers = false
        last.lift()
        await settle { last.notice != nil && !last.isBusy }
        #expect(last.isSealed && last.headline.title == "The network block is still up." && last.headline.detail?.contains("restart") == true)
    }

    @Test func aMacWithoutSwitchableBluetoothLeavesItAlone() async {
        let bench = Bench()
        bench.hasBluetooth = false
        let (model, _, _) = model(bench)
        #expect(!model.does(.switchesBluetoothOff))
        model.seal()
        await settle { model.isSealed }
        #expect(!bench.log.contains { $0.hasPrefix("bluetooth") })
    }

    @Test func thePaletteLocksSealsAndLifts() async throws {
        let bench = Bench(), (model, _, _) = model(bench)
        #expect(model.commands(matching: "").map(\.title) == ["Lock down now", "Seal this Mac off"])
        try #require(model.commands(matching: "").last).run()
        await settle { model.isSealed }
        #expect(model.commands(matching: "").map(\.title) == ["Lock down now", "Lift the lockdown"] && !model.isSearchable)
        try #require(model.commands(matching: "").last).run()
        await settle { !model.isSealed }
    }
}
