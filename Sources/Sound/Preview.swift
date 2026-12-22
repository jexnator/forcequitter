#if DEBUG
import Foundation
import Hardware
import ModuleKit
import SoundCore

/// Devices that exist on paper only, for screenshots. Debug builds only.
@MainActor
public enum SoundPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    /// Sound devices that do nothing, with what a desk usually has.
    struct Desk: SoundSystem {
        var sound = 1, isMuted = false, isInCall = false

        func devices(_ direction: Direction) -> [SoundDevice] {
            direction == .output
                ? [SoundDevice(id: 1, name: "MacBook Pro Speakers", kind: .builtIn, volume: 0.62, isMuted: false, isDefault: sound == 1),
                   SoundDevice(id: 2, name: "Meridian 34 Ultrawide", kind: .display, isDefault: sound == 2),
                   SoundDevice(id: 3, name: "Studio Headphones", kind: .bluetooth, volume: 0.4, isMuted: false, isDefault: sound == 3)]
                : [SoundDevice(id: 4, name: "MacBook Pro Microphone", kind: .builtIn, volume: 0.75, isMuted: isMuted, isDefault: true),
                   SoundDevice(id: 5, name: "Podcast Mic", kind: .usb, volume: 0.5, isMuted: isMuted),
                   SoundDevice(id: 6, name: "Adas iPhone Microphone", kind: .phone)]
        }

        func cameras() -> [Camera] { [Camera(id: 9, name: "FaceTime HD Camera", isInUse: isInCall), Camera(id: 10, name: "Adas iPhone Camera")] }
        func programs() -> [Program]? {
            [Program(pid: 1, playing: [1]), Program(pid: 2, playing: isInCall ? [3] : nil, listening: isInCall ? [5] : nil)].filter { $0.playing != nil }
        }
        func choose(_ device: UInt32, for direction: Direction) -> Bool { true }
        func setVolume(_ volume: Double, of device: UInt32, _ direction: Direction) -> Bool { true }
        func setMuted(_ isMuted: Bool, of device: UInt32, _ direction: Direction) -> Bool { true }
        func watch(_ what: Attention, _ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
            onChange()
            return {}
        }
    }

    private static func scene(_ name: String, area: SoundModel.Area, _ desk: Desk = Desk(), setup: @escaping @MainActor @Sendable (SoundModel) -> Void = { _ in }) -> Scene {
        let real = SoundModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let world = SoundModel.World(system: desk, display: DisplaySound(ask: { _ in .init(display: 2, reading: Reading(current: 30, maximum: 100)) }, set: { _ in }),
                                         app: { SoundApp(id: $0, name: $0 == 1 ? "Paperboat" : "Huddle", path: $0 == 1 ? "/Applications/Paperboat.app" : "/Applications/Huddle.app") },
                                         show: { _ in }, openPrivacy: { _ in })
            let model = SoundModel(context: context, world: world)
            model.area = area
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("sound", area: .output),
        scene("sound-display", area: .output, Desk(sound: 2, isInCall: true)),
        scene("sound-input", area: .input),
        scene("sound-call", area: .input, Desk(isInCall: true)),
        scene("sound-muted", area: .input, Desk(isMuted: true, isInCall: true)) { $0.setKeepsMuted(true) },
        scene("sound-camera", area: .camera, Desk(isInCall: true)),
    ]
}
#endif
