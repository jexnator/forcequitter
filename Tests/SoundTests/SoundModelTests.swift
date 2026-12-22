import ForcequitterKit
import Foundation
import Testing
@testable import Hardware
@testable import ModuleKit
@testable import Sound
@testable import SoundCore

/// Sound devices that exist only here, with a record of what was asked of them.
private final class Studio: SoundSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var out = [SoundDevice(id: 1, name: "Speakers", kind: .builtIn, volume: 0.5, isMuted: false, isDefault: true),
                       SoundDevice(id: 2, name: "Wide Display", kind: .display),
                       SoundDevice(id: 3, name: "Buds", kind: .bluetooth, volume: 0.3, isMuted: false)]
    private var into = [SoundDevice(id: 4, uid: "built-in", name: "Built-in Mic", kind: .builtIn, volume: 0.8, isMuted: false, isDefault: true),
                        SoundDevice(id: 5, uid: "desk", name: "Desk Mic", kind: .usb, volume: 0.6)]
    private var lenses = [Camera(id: 9, name: "Lid Camera")]
    private var running: [Program]? = []
    private var listeners: [Int: @Sendable () -> Void] = [:]
    private var watches = 0
    /// Devices that refuse to become the default.
    var stubborn: Set<UInt32> = []

    var listenerCount: Int { lock.withLock { listeners.count } }
    var watchCount: Int { lock.withLock { watches } }

    func devices(_ direction: Direction) -> [SoundDevice] { lock.withLock { direction == .output ? out : into } }
    func cameras() -> [Camera] { lock.withLock { lenses } }
    func programs() -> [Program]? { lock.withLock { running } }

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

    func watch(_ what: Attention, _ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let number = lock.withLock { watches += 1; listeners[watches] = onChange; return watches }
        // As Core Audio does: the first word comes once the listeners are in place.
        onChange()
        return { [self] in lock.withLock { listeners[number] = nil } }
    }

    /// Something happens outside of the app, and Core Audio says so.
    func happen(out change: ((inout [SoundDevice]) -> Void)? = nil, into other: ((inout [SoundDevice]) -> Void)? = nil,
                programs: [Program]?? = nil, isCameraOn: Bool? = nil) {
        lock.withLock {
            change?(&out)
            other?(&into)
            if let programs { running = programs }
            if let isCameraOn { lenses[0].isInUse = isCameraOn }
            return Array(listeners.values)
        }.forEach { $0() }
    }

    private func change(_ direction: Direction, _ work: (inout [SoundDevice]) -> Bool) -> Bool {
        lock.withLock { direction == .output ? work(&out) : work(&into) }
    }
}

/// A display with a volume of its own, which takes its time to say so.
private final class Panel: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Reading?
    private var asked = 0
    private var gate: CheckedContinuation<Void, Never>?
    var isSlow = false

    init(_ volume: Int?) { value = volume.map { Reading(current: $0, maximum: 50) } }

    var volume: Int? { lock.withLock { value?.current } }
    var questions: Int { lock.withLock { asked } }
    func turn(to volume: Int) { lock.withLock { value = Reading(current: volume, maximum: 50) } }

    var sound: DisplaySound {
        DisplaySound(ask: { [self] device in
            guard device == "Wide Display" else { return nil }
            let answer = lock.withLock { asked += 1; return value }
            if isSlow { await withCheckedContinuation { gate in lock.withLock { self.gate = gate } } }
            return answer.map { .init(display: 77, reading: $0) }
        }, set: { [self] volume in lock.withLock { value = volume.reading } })
    }

    func answer() async {
        while lock.withLock({ gate == nil }) { try? await Task.sleep(for: .milliseconds(2)) }
        lock.withLock { (gate, gate = nil).0 }?.resume()
    }
}

@MainActor
@Suite(.serialized)
struct SoundModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    private final class Log: @unchecked Sendable { var pages: [String] = [], shown: [String] = [] }

    /// Process 71 is a helper of the app with number 70, 90 is a service without an app, and
    /// nothing is known about any other.
    private func model(_ studio: Studio, _ panel: Panel = Panel(nil), log: Log = Log()) -> (SoundModel, ModuleContext) {
        let context = ModuleContext(host: ModuleHost(root: .off), directory: directory, pulse: Pulse(), name: "Sound")
        let apps: [Int32: SoundApp] = [70: SoundApp(id: 70, name: "Huddle", path: "/Applications/Huddle.app"), 71: SoundApp(id: 70, name: "Huddle", path: "/Applications/Huddle.app"),
                                       80: SoundApp(id: 80, name: "Paperboat", path: "/Applications/Paperboat.app"), 90: SoundApp(id: 90, name: "Siri", path: "/usr/libexec/siri")]
        let world = SoundModel.World(system: studio, display: panel.sound, app: { apps[$0] }, show: { log.shown.append($0.name) }, openPrivacy: { log.pages.append($0) })
        return (SoundModel(context: context, world: world), context)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theDevicesAreOnlyFollowedWhileTheyCanBeSeen() async {
        let studio = Studio(), (model, context) = model(studio)
        model.start()
        #expect(studio.watchCount == 0 && model.outputs.isEmpty, "nothing is listened to before anybody looks")
        // The two shortcuts are on offer from the start, without keys of their own.
        #expect(context.host.shortcuts.entries.map(\.title) == ["Sound on or off", "Microphone on or off"])
        #expect(context.host.shortcuts.entries.allSatisfy { $0.group == "Sound" && $0.shortcut == nil })

        model.attention(true)
        #expect(studio.listenerCount == 1 && model.outputs.count == 3 && model.inputs.count == 2, "the devices are there with the page")
        await settle { !model.cameras.isEmpty }
        #expect(model.cameras.count == 1)
        #expect(context.notes == ["Follows the sound devices and cameras"])
        model.attention(true)
        #expect(studio.watchCount == 1, "looking again is not listening twice")
        // An app opens the microphone and the camera: Core Audio says so, and it shows.
        studio.happen(programs: [Program(pid: 71, listening: [4])], isCameraOn: true)
        await settle { !model.listening.isEmpty }
        #expect(model.listening.map(\.name) == ["Huddle"] && model.cameras.first?.isInUse == true)
        model.attention(false)
        #expect(studio.listenerCount == 0 && context.notes.isEmpty)
        context.revoke()
        #expect(context.isClear && context.host.shortcuts.entries.isEmpty)
    }

    @Test func theHeadlineSaysWhereTheSoundGoesAndWhoPlays() async {
        let studio = Studio(), (model, _) = model(studio)
        model.attention(true)
        #expect(model.scopes.map(\.title) == ["Output", "Microphone", "Camera"] && !model.isSearchable)
        #expect(model.headline == Headline(title: "Sound goes to Speakers.", detail: "At 50 %."))
        // A slider is dragged while a look is under way: what it says is newer.
        for step in 1...40 {
            model.setVolume(0.5 + Double(step) / 100, of: model.outputs[0], .output)
            studio.happen()
            if step.isMultiple(of: 8) { try? await Task.sleep(for: .milliseconds(3)) }
            #expect(model.outputs[0].volume == 0.5 + Double(step) / 100)
        }
        model.setVolume(0.5, of: model.outputs[0], .output)
        // Its two processes are one app, and one that is gone already is nobody.
        studio.happen(programs: [Program(pid: 70, playing: [1]), Program(pid: 71, playing: [1, 3]), Program(pid: 999, playing: [1])])
        await settle { !model.playing.isEmpty }
        #expect(model.playing.map(\.name) == ["Huddle"] && model.playing[0].devices == [1, 3] && model.headline.detail == "Huddle is playing, at 50 %.")
        #expect(model.isBusy(model.outputs[0], .output) && model.isBusy(model.outputs[2], .output) && !model.isBusy(model.outputs[1], .output))
        // One that plays through another device says nothing about this one.
        studio.happen(programs: [Program(pid: 80, playing: [3])])
        await settle { model.playing.map(\.name) == ["Paperboat"] }
        #expect(model.headline.detail == "At 50 %." && model.playing.count == 1)
        studio.happen(programs: [Program(pid: 80, playing: [1]), Program(pid: 70, playing: [1])])
        await settle { model.playing.count == 2 }
        #expect(model.headline.detail == "Paperboat and Huddle are playing, at 50 %.")
        model.setSilent(true, model.outputs[0])
        #expect(model.headline.detail == "Muted, while Paperboat and Huddle play.")
        let three = [1, 2, 3].map { SoundApp(id: $0, name: "App", path: "") }
        #expect(SoundModel.list(three) == "3 apps")
        model.scope = "nonsense"
        #expect(model.area == .output)
    }

    @Test func theHeadlineSaysWhoReallyListens() async {
        let studio = Studio(), (model, _) = model(studio)
        model.attention(true)
        model.scope = "input"
        #expect(model.headline == Headline(title: "Nobody is listening.", detail: "Muted here, it is muted for every app."))
        // Through the one the app has picked, whatever macOS listens through.
        studio.happen(programs: [Program(pid: 71, listening: [5])])
        await settle { !model.listening.isEmpty }
        #expect(model.headline == Headline(title: "Huddle is listening.", detail: "Through Desk Mic.", isAlert: true))
        studio.happen(programs: [Program(pid: 71, listening: [5]), Program(pid: 90, listening: [4])])
        await settle { model.listening.count == 2 }
        #expect(model.headline == Headline(title: "Huddle and Siri are listening.", detail: "Through Built-in Mic and Desk Mic.", isAlert: true))
        // The microphone of macOS alone is muted: the app with the other one still hears.
        studio.happen(into: { $0[0].isMuted = true })
        await settle { model.inputs[0].isMuted == true }
        #expect(model.headline == Headline(title: "Huddle is listening.", detail: "Through Desk Mic.", isAlert: true) && !model.isMuted)
        // Muted here, all of them are, and that is what is said.
        model.setMuted(true)
        #expect(model.headline == Headline(title: "The microphone is muted.", detail: "Huddle and Siri have it open and hear nothing."))
        studio.happen(programs: [Program(pid: 71, listening: [5])])
        await settle { model.listening.count == 1 }
        #expect(model.headline.detail == "Huddle has it open and hears nothing.")
        studio.happen(programs: [])
        await settle { model.listening.isEmpty }
        #expect(model.headline == Headline(title: "The microphone is muted.", detail: "For every app, whichever microphone it uses."))

        // The one macOS listens through is a phone, which cannot be muted: nothing claims it is.
        studio.happen(into: {
            $0.append(SoundDevice(id: 6, uid: "phone", name: "Phone Mic", kind: .phone, isDefault: true))
            $0[0].isDefault = false
        })
        await settle { model.inputs.count == 3 }
        #expect(model.headline == Headline(title: "Phone Mic stays open.", detail: "macOS cannot mute it. The others are muted."))
        model.setMuted(false)
        #expect(model.headline == Headline(title: "Nobody is listening.", detail: "No app has a microphone open."))
        studio.happen(into: {
            $0.removeLast()
            $0[0].isDefault = true
        })
        await settle { model.inputs.count == 2 }

        // An app that made a device of its own out of others does not name them: whatever runs is it.
        model.setMuted(false)
        studio.happen(into: { $0[1].isInUse = true }, programs: [Program(pid: 70, listening: [4711])])
        await settle { !model.listening.isEmpty }
        #expect(model.headline == Headline(title: "Huddle is listening.", detail: "Through Desk Mic.", isAlert: true) && model.isBusy(model.inputs[1], .input))
        // A macOS that keeps no list of programs: what can be said is said, and no more.
        studio.happen(programs: .some(nil))
        await settle { !model.namesApps }
        #expect(model.headline == Headline(title: "A microphone is open.", detail: "Desk Mic. This macOS does not say for which app.", isAlert: true) && model.isBusy(model.inputs[1], .input))
        studio.happen(into: { $0 = [] })
        await settle { model.inputs.isEmpty }
        #expect(model.headline.title == "Nothing to listen through.")

        model.scope = "camera"
        #expect(model.headline == Headline(title: "The camera is off.", detail: "No app is using it."))
        studio.happen(isCameraOn: true)
        await settle { model.cameras[0].isInUse }
        #expect(model.headline == Headline(title: "The camera is on.", detail: "Control Center in the menu bar names the app.", isAlert: true))
    }

    @Test func aDeviceIsChosenTurnedUpAndMuted() async {
        let studio = Studio(), log = Log(), (model, context) = model(studio, log: log)
        model.attention(true)
        model.choose(model.outputs[2], for: .output)
        #expect(model.chosen(.output)?.name == "Buds" && studio.devices(.output)[2].isDefault && model.headline.title == "Sound goes to Buds.")
        // Out of range is brought back into it.
        model.setVolume(1.4, of: model.outputs[2], .output)
        #expect(model.outputs[2].volume == 1 && studio.devices(.output)[2].volume == 1)
        model.setSilent(true, model.outputs[2])
        #expect(model.outputs[2].isMuted == true && model.headline.detail == "Muted." && studio.devices(.output)[2].volume == 1, "muted keeps its volume")
        model.setSilent(false, model.outputs[2])
        #expect(model.outputs[2].isMuted == false)
        // A display that does not answer has nothing to set: asking changes nothing.
        model.setSilent(true, model.outputs[1])
        model.setVolume(0.2, of: model.outputs[1], .output)
        #expect(model.outputs[1].volume == nil && model.outputs[1].isMuted == nil)

        // A device that macOS does not switch to: said, and nothing changes.
        studio.stubborn = [1]
        model.choose(model.outputs[0], for: .output)
        #expect(model.headline == Headline(title: "Speakers did not take over.", detail: "macOS refused to switch to it.", isAlert: true) && model.chosen(.output)?.name == "Buds")
        // The way to the list of apps that may listen, to the one for the camera, and to an app.
        model.openPrivacy(for: .input)
        model.openPrivacy(for: .camera)
        var isDismissed = false
        context.host.onDismiss = { isDismissed = true }
        model.show(SoundApp(id: 70, name: "Huddle", path: "/Applications/Huddle.app"))
        #expect(log.pages == ["Privacy_Microphone", "Privacy_Camera"] && log.shown == ["Huddle"] && isDismissed)
    }

    @Test func keptMutedIsASwitchThatHoldsOverARestart() async throws {
        let studio = Studio()
        var (model, context) = model(studio)
        model.start()
        model.attention(true)
        #expect(model.states.isEmpty)
        model.setKeepsMuted(true)
        #expect(model.keepsMuted && model.isMuted && model.states.map(\.title) == ["Microphone stays muted"])
        #expect(context.notes.contains("Keeps the microphones muted"))
        // With the panel closed, something turns one back on.
        model.attention(false)
        studio.happen(into: { $0[1].volume = 1 })
        await settle { studio.devices(.input)[1].volume == 0 }
        #expect(studio.devices(.input)[1].volume == 0)

        // Forcequitter quits: the microphones are given back, and the switch stays where it was.
        context.revoke()
        #expect(studio.devices(.input).map(\.isSilent) == [false, false] && studio.devices(.input)[1].volume == 0.6 && studio.listenerCount == 0)
        (model, context) = self.model(studio)
        #expect(!model.keepsMuted)
        model.start()
        #expect(model.keepsMuted && studio.devices(.input).allSatisfy(\.isSilent))
        // The chip ends it, and everything is as it was.
        try #require(model.states.first).end()
        #expect(!model.keepsMuted && model.states.isEmpty && studio.devices(.input).map(\.volume) == [0.8, 0.6] && studio.devices(.input)[0].isMuted == false && context.notes.isEmpty)
        (model, context) = self.model(studio)
        model.start()
        #expect(!model.keepsMuted && !studio.devices(.input).contains(where: \.isSilent))

        // Muted once, it stays so over a restart as well, and what it was before is not forgotten.
        model.setMuted(true)
        context.revoke()
        #expect(studio.devices(.input).map(\.isSilent) == [true, true])
        (model, context) = self.model(studio)
        model.toggleMicrophone()
        #expect(studio.devices(.input).map(\.volume) == [0.8, 0.6] && studio.devices(.input)[0].isMuted == false)

        // One that macOS has no way to mute is named, wherever "muted" would claim too much.
        studio.happen(into: { $0.append(SoundDevice(id: 6, uid: "phone", name: "Phone Mic", kind: .phone)) })
        var said: [Headline] = []
        context.host.onAnnounce = { said.append($0) }
        model.toggleMicrophone()
        #expect(said.last == Headline(title: "The microphone is muted.", detail: "All but Phone Mic, which macOS cannot mute.") && model.isMuted)
        studio.happen(programs: [Program(pid: 70, listening: [6])])
        model.attention(true)
        await settle { !model.listening.isEmpty }
        model.scope = "input"
        #expect(model.headline == Headline(title: "Huddle is listening.", detail: "Through Phone Mic.", isAlert: true))
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aDisplayIsTurnedUpOverItsOwnChannel() async throws {
        let studio = Studio(), panel = Panel(20), (model, context) = model(studio, panel)
        var said: [Headline] = []
        context.host.onAnnounce = { said.append($0) }
        model.attention(true)
        #expect(panel.questions == 0, "a display the sound does not go to is not asked")
        model.choose(model.outputs[1], for: .output)
        await settle { model.outputs[1].volume != nil }
        #expect(model.outputs[1].volume == 0.4 && model.headline == Headline(title: "Sound goes to Wide Display.", detail: "At 40 %.") && !model.isAsking)
        model.setVolume(0.7, of: model.outputs[1], .output)
        #expect(panel.volume == 35 && model.outputs[1].volume == 0.7)
        // It has no mute that could be relied on: all the way down, and back.
        model.setSilent(true, model.outputs[1])
        #expect(panel.volume == 0 && model.headline.detail == "Muted.")
        model.setSilent(false, model.outputs[1])
        #expect(panel.volume == 35)
        // What Core Audio says about something else leaves it alone, and asks nobody again.
        studio.happen(programs: [Program(pid: 80, playing: [2])])
        await settle { !model.playing.isEmpty }
        #expect(model.outputs[1].volume == 0.7 && panel.questions == 1)

        // Turned up on the display itself while nobody looked: asked again with the next look.
        model.attention(false)
        panel.turn(to: 10)
        model.attention(true)
        await settle { model.outputs[1].volume == 0.2 }
        #expect(model.outputs[1].volume == 0.2 && panel.questions == 2)
        // A slider that is moved while the display is still answering is newer than the answer.
        model.attention(false)
        panel.isSlow = true
        model.attention(true)
        model.setVolume(0.9, of: model.outputs[1], .output)
        await panel.answer()
        await settle { !model.isAsking }
        #expect(model.outputs[1].volume == 0.9 && panel.volume == 45)

        // From anywhere, with the panel closed: the display is asked first, then told.
        panel.isSlow = false
        model.attention(false)
        panel.turn(to: 30)
        model.toggleSound()
        await settle { said.count == 1 }
        #expect(panel.volume == 0 && said.last == Headline(title: "Sound is muted.", detail: "Wide Display"))
        model.toggleSound()
        await settle { said.count == 2 }
        #expect(panel.volume == 30 && said.last?.title == "Sound is on again.")
        try #require(model.commands(matching: "volume 40").first).run()
        await settle { said.count == 3 }
        #expect(panel.volume == 20 && said.last == Headline(title: "The volume is at 40 %.", detail: "Wide Display"))
    }

    @Test func whatHasNoVolumeSaysSo() async throws {
        let studio = Studio(), (model, context) = model(studio)
        var said: [Headline] = []
        context.host.onAnnounce = { said.append($0) }
        // The sound goes to a display that answers nobody: said, not pretended.
        studio.happen(out: { $0 = [SoundDevice(id: 2, name: "Wide Display", kind: .display, isDefault: true)] })
        model.toggleSound()
        await settle { said.count == 1 }
        #expect(said.last == Headline(title: "Wide Display cannot be muted.", detail: "It has neither a mute nor a volume a Mac can set.", isAlert: true))
        model.setVolume(toPercent: 40)
        await settle { said.count == 2 }
        #expect(said.last == Headline(title: "The volume is set on the device itself.", detail: "Wide Display", isAlert: true))
        model.attention(true)
        await settle { !model.isAsking }
        #expect(model.headline == Headline(title: "Sound goes to Wide Display.", detail: "Nothing is playing."))
        studio.happen(into: { $0 = [SoundDevice(id: 6, uid: "phone", name: "Phone Mic", kind: .phone, isDefault: true)] })
        model.toggleMicrophone()
        #expect(said.last?.title == "Phone Mic cannot be muted." && !model.isMuted)
    }

    @Test func thePaletteReachesEverythingWithoutAnybodyLooking() async throws {
        let studio = Studio(), (model, context) = model(studio)
        var said: [Headline] = []
        context.host.onAnnounce = { said.append($0) }
        model.start()
        // Nobody looks at the module: the press asks the devices afresh.
        try #require(model.commands(matching: "").first { $0.id == "sound.microphone" }).run()
        #expect(studio.devices(.input).allSatisfy(\.isSilent) && said.last == Headline(title: "The microphone is muted.", detail: "For every app, whichever microphone it uses."))
        #expect(studio.listenerCount == 0)
        try #require(model.commands(matching: "").first { $0.id == "sound.microphone" }).run()
        #expect(!studio.devices(.input).contains(where: \.isSilent) && said.last == Headline(title: "The microphone is on again.", detail: "Built-in Mic"))
        try #require(model.commands(matching: "").first { $0.title == "Keep the microphone muted" }).run()
        #expect(model.keepsMuted)
        try #require(model.commands(matching: "").first { $0.title == "Turn the microphone on again" }).run()
        #expect(!model.keepsMuted && !studio.devices(.input).contains(where: \.isSilent))

        try #require(model.commands(matching: "").first { $0.id == "sound.mute" }).run()
        await settle { studio.devices(.output)[0].isMuted == true }
        #expect(said.last == Headline(title: "Sound is muted.", detail: "Speakers"))
        // A volume that was asked for is to be heard.
        let answer = try #require(model.commands(matching: "vol 40").first)
        #expect(answer.isAnswer && answer.title == "Set the volume to 40 %")
        answer.run()
        await settle { studio.devices(.output)[0].volume == 0.4 }
        #expect(studio.devices(.output)[0].isMuted == false)

        // Devices are only offered once somebody types, and never the one that is in use.
        #expect(model.commands(matching: "").count == 3)
        model.attention(true)
        #expect(model.commands(matching: "bu").map(\.title).suffix(3) == ["Sound to Wide Display", "Sound to Buds", "Listen through Desk Mic"])
        try #require(model.commands(matching: "desk").last).run()
        #expect(studio.devices(.input)[1].isDefault)
    }
}
