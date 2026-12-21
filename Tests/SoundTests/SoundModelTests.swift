import ForcequitterKit
import Foundation
import Testing
@testable import ModuleKit
@testable import Sound
@testable import SoundCore

/// Sound devices that exist only here, with a record of what was asked of them.
private final class Studio: SoundSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var out = [SoundDevice(id: 1, name: "Speakers", kind: .builtIn, volume: 0.5, isMuted: false, isDefault: true),
                       SoundDevice(id: 2, name: "Wide Display", kind: .display),
                       SoundDevice(id: 3, name: "Buds", kind: .bluetooth, volume: 0.3, isMuted: false)]
    private var into = [SoundDevice(id: 4, name: "Built-in Mic", kind: .builtIn, volume: 0.8, isMuted: false, isDefault: true),
                        SoundDevice(id: 5, name: "Desk Mic", kind: .usb, volume: 0.6)]
    private var lenses = [Camera(id: 9, name: "Lid Camera")]
    private var open: [Listener] = []
    private var changed: (@Sendable () -> Void)?
    private var watches = 0
    /// Devices that refuse to become the default.
    var stubborn: Set<UInt32> = []

    var isWatched: Bool { lock.withLock { changed != nil } }
    var watchCount: Int { lock.withLock { watches } }

    func devices(_ direction: Direction) -> [SoundDevice] { lock.withLock { direction == .output ? out : into } }
    func cameras() -> [Camera] { lock.withLock { lenses } }
    func listeners() -> [Listener] { lock.withLock { open } }

    func choose(_ device: UInt32, for direction: Direction) -> Bool {
        guard !stubborn.contains(device) else { return false }
        return change(direction) { devices in
            guard devices.contains(where: { $0.id == device }) else { return false }
            for index in devices.indices { devices[index].isDefault = devices[index].id == device }
            return true
        }
    }

    func setVolume(_ volume: Double, of device: UInt32, _ direction: Direction) -> Bool {
        change(direction) { devices in
            guard let index = devices.firstIndex(where: { $0.id == device }), devices[index].volume != nil else { return false }
            devices[index].volume = volume
            return true
        }
    }

    func setMuted(_ isMuted: Bool, of device: UInt32, _ direction: Direction) -> Bool {
        change(direction) { devices in
            guard let index = devices.firstIndex(where: { $0.id == device }), devices[index].isMuted != nil else { return false }
            devices[index].isMuted = isMuted
            return true
        }
    }

    func watch(_ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        lock.withLock { changed = onChange; watches += 1 }
        return { self.lock.withLock { self.changed = nil } }
    }

    /// Something happens outside of the app: an app opens the microphone and the camera.
    func startCall() {
        lock.withLock {
            into[0].isInUse = true
            lenses[0].isInUse = true
            open = [Listener(pid: 77, bundle: "us.huddle.app"), Listener(pid: 78), Listener(pid: 79, bundle: "us.huddle.app")]
            return changed
        }?()
    }

    /// A headset that plays music: its one device runs, and nobody takes sound in.
    func playThroughHeadset() {
        lock.withLock {
            into[0].isInUse = true
            open = []
        }
    }

    /// The device sound goes to is replaced by one that can be neither muted nor turned down.
    func plugInDisplayOnly() {
        lock.withLock { out = [SoundDevice(id: 2, name: "Wide Display", kind: .display, isDefault: true)] }
    }

    private func change(_ direction: Direction, _ work: (inout [SoundDevice]) -> Bool) -> Bool {
        lock.withLock { direction == .output ? work(&out) : work(&into) }
    }
}

@MainActor
@Suite(.serialized)
struct SoundModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func model(_ studio: Studio) -> (SoundModel, ModuleContext, () -> [String]) {
        final class Log: @unchecked Sendable { var pages: [String] = [] }
        let log = Log(), context = ModuleContext(host: ModuleHost(root: .off), directory: directory, pulse: Pulse(), name: "Sound")
        // The helper of the call has no name worth showing, and its two processes are one app.
        let world = SoundModel.World(system: studio, name: { $0.bundle.isEmpty ? nil : "Huddle" }, openPrivacy: { log.pages.append($0) })
        let model = SoundModel(context: context, world: world)
        return (model, context, { log.pages })
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theDevicesAreOnlyFollowedWhileTheyCanBeSeen() async {
        let studio = Studio(), (model, context, _) = model(studio)
        model.start()
        #expect(!studio.isWatched && model.outputs.isEmpty, "nothing is listened to before anybody looks")
        // The two shortcuts are on offer from the start, without keys of their own.
        #expect(context.host.shortcuts.entries.map(\.title) == ["Sound on or off", "Microphone on or off"])
        #expect(context.host.shortcuts.entries.allSatisfy { $0.group == "Sound" && $0.shortcut == nil })

        model.attention(true)
        #expect(studio.isWatched && model.outputs.count == 3 && model.inputs.count == 2 && model.cameras.count == 1)
        #expect(context.notes == ["Follows the sound devices and cameras"])
        model.attention(true)
        #expect(studio.watchCount == 1, "looking again is not listening twice")
        // An app opens the microphone and the camera: Core Audio says so, and it shows.
        studio.startCall()
        await settle { model.inputs.first?.isInUse == true }
        #expect(model.cameras.first?.isInUse == true)
        model.attention(false)
        #expect(!studio.isWatched && context.notes.isEmpty)
        context.revoke()
        #expect(context.isClear && context.host.shortcuts.entries.isEmpty)
    }

    @Test func theHeadlineSaysWhereTheSoundGoesAndWhetherSomethingIsOn() async {
        let studio = Studio(), (model, _, _) = model(studio)
        model.attention(true)
        #expect(model.scopes.map(\.title) == ["Output", "Input", "Camera"] && !model.isSearchable)
        #expect(model.headline == Headline(title: "Sound goes to Speakers.", detail: "At 50 %."))
        model.scope = "input"
        #expect(model.headline == Headline(title: "Nobody is listening.", detail: "Built-in Mic."))
        model.scope = "camera"
        #expect(model.headline == Headline(title: "The camera is off.", detail: "No app is using it."))
        // A call starts: both are events, and are said as such.
        studio.startCall()
        await settle { model.cameras.first?.isInUse == true }
        #expect(model.headline == Headline(title: "The camera is on.", detail: "Lid Camera is in use by an app.", isAlert: true))
        model.scope = "input"
        #expect(model.headline == Headline(title: "Huddle is listening.", detail: "Through Built-in Mic.", isAlert: true) && model.listening == ["Huddle"])
        #expect(SoundModel.who(["Huddle", "Notes"]) == "Huddle and Notes are listening." && SoundModel.who(["A", "B", "C"]) == "3 apps are listening.")
        // Muted, the open microphone hears nothing, and that is what is said.
        model.setSilent(true, model.inputs[0], .input)
        #expect(model.headline == Headline(title: "The microphone is muted.", detail: "Built-in Mic, open in Huddle."))
        // A device that plays as well as listens runs while it plays. That alone is nobody listening.
        model.setSilent(false, model.inputs[0], .input)
        studio.playThroughHeadset()
        model.attention(false)
        model.attention(true)
        #expect(model.headline == Headline(title: "Nobody is listening.", detail: "Built-in Mic.") && model.inputs[0].isInUse == false)
        model.scope = "nonsense"
        #expect(model.area == .output)
    }

    @Test func aDeviceIsChosenTurnedUpAndMuted() async {
        let studio = Studio(), (model, _, pages) = model(studio)
        model.attention(true)
        model.choose(model.outputs[2], for: .output)
        #expect(model.chosen(.output)?.name == "Buds" && studio.devices(.output)[2].isDefault && model.headline.title == "Sound goes to Buds.")
        // Out of range is brought back into it.
        model.setVolume(1.4, of: model.outputs[2], .output)
        #expect(model.outputs[2].volume == 1 && studio.devices(.output)[2].volume == 1)
        model.setSilent(true, model.outputs[2], .output)
        #expect(model.outputs[2].isMuted == true && model.headline.detail == "Muted." && studio.devices(.output)[2].volume == 1, "muted keeps its volume")
        model.setSilent(false, model.outputs[2], .output)
        #expect(model.outputs[2].isMuted == false)

        // A microphone without a mute is turned all the way down, and comes back to where it was.
        let desk = model.inputs[1]
        model.setSilent(true, desk, .input)
        #expect(model.inputs[1].volume == 0 && model.inputs[1].isSilent)
        model.setSilent(false, model.inputs[1], .input)
        #expect(model.inputs[1].volume == 0.6)
        // A display has nothing to set: asking changes nothing.
        model.setSilent(true, model.outputs[1], .output)
        model.setVolume(0.2, of: model.outputs[1], .output)
        #expect(model.outputs[1].volume == nil && model.outputs[1].isMuted == nil)

        // A device that macOS does not switch to: said, and nothing changes.
        studio.stubborn = [1]
        model.choose(model.outputs[0], for: .output)
        #expect(model.headline == Headline(title: "Speakers did not take over.", detail: "macOS refused to switch to it.", isAlert: true) && model.chosen(.output)?.name == "Buds")
        // The way to the list of apps that may listen, and to the one for the camera.
        model.openPrivacy(for: .input)
        model.openPrivacy(for: .camera)
        #expect(pages() == ["Privacy_Microphone", "Privacy_Camera"])
    }

    @Test func aShortcutMutesFromAnywhereWithoutAnybodyLooking() async throws {
        let studio = Studio(), (model, context, _) = model(studio)
        var said: [Headline] = []
        context.host.onAnnounce = { said.append($0) }
        model.start()
        // Nobody looks at the module: the press asks the device afresh.
        model.toggleMute(.input)
        #expect(studio.devices(.input)[0].isMuted == true && said.last == Headline(title: "Microphone is muted.", detail: "Built-in Mic") && !studio.isWatched)
        model.toggleMute(.input)
        #expect(studio.devices(.input)[0].isMuted == false && said.last?.title == "Microphone is on again.")
        try #require(model.commands(matching: "").first { $0.id == "sound.mute" }).run()
        #expect(studio.devices(.output)[0].isMuted == true && said.last == Headline(title: "Sound is muted.", detail: "Speakers"))
        // Devices are only offered once somebody types, and never the one that is in use.
        #expect(model.commands(matching: "").count == 2)
        model.attention(true)
        #expect(model.commands(matching: "bu").map(\.title).suffix(3) == ["Sound to Wide Display", "Sound to Buds", "Listen through Desk Mic"])
        try #require(model.commands(matching: "desk").last).run()
        #expect(studio.devices(.input)[1].isDefault)

        // The sound goes to a display that can be neither muted nor turned down: said, not pretended.
        studio.plugInDisplayOnly()
        model.toggleMute(.output)
        #expect(said.last == Headline(title: "Wide Display cannot be muted.", detail: "It has neither a mute nor a volume macOS can set.", isAlert: true))
    }
}
