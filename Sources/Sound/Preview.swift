#if DEBUG
import Foundation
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
        var isListening = false

        func devices(_ direction: Direction) -> [SoundDevice] {
            direction == .output
                ? [SoundDevice(id: 1, name: "MacBook Pro Speakers", kind: .builtIn, volume: 0.62, isMuted: false, isDefault: true, isInUse: true),
                   SoundDevice(id: 2, name: "Meridian 34 Ultrawide", kind: .display),
                   SoundDevice(id: 3, name: "Studio Headphones", kind: .bluetooth, volume: 0.4, isMuted: false)]
                : [SoundDevice(id: 4, name: "MacBook Pro Microphone", kind: .builtIn, volume: 0.75, isMuted: false, isDefault: true, isInUse: isListening),
                   SoundDevice(id: 5, name: "Podcast Mic", kind: .usb, volume: 0.5, isMuted: false)]
        }

        func cameras() -> [Camera] { [Camera(id: 9, name: "FaceTime HD Camera", isInUse: isListening)] }
        func listeners() -> [Listener] { isListening ? [Listener(pid: 1, bundle: "com.huddle.app")] : [] }
        func choose(_ device: UInt32, for direction: Direction) -> Bool { true }
        func setVolume(_ volume: Double, of device: UInt32, _ direction: Direction) -> Bool { true }
        func setMuted(_ isMuted: Bool, of device: UInt32, _ direction: Direction) -> Bool { true }
        func watch(_ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void { {} }
    }

    private static func scene(_ name: String, area: SoundModel.Area, isListening: Bool = false) -> Scene {
        let real = SoundModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = SoundModel(context: context, world: SoundModel.World(system: Desk(isListening: isListening), name: { _ in "Huddle" }, openPrivacy: { _ in }))
            model.area = area
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("sound", area: .output),
        scene("sound-input", area: .input, isListening: true),
        scene("sound-camera", area: .camera, isListening: true),
    ]
}
#endif
