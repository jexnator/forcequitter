#if DEBUG
import BoostCore
import Foundation
import ModuleKit

/// Boost with invented apps and nothing behind it, for screenshots. Debug builds only.
@MainActor
public enum BoostPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    /// Apps that exist on every Mac, so their icons are real.
    static let apps = [
        BoostApp(id: "com.apple.Safari", pid: 501, name: "Safari", path: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"),
        BoostApp(id: "com.apple.mail", pid: 502, name: "Mail", path: "/System/Applications/Mail.app"),
        BoostApp(id: "com.apple.Music", pid: 503, name: "Music", path: "/System/Applications/Music.app"),
        BoostApp(id: "com.apple.Photos", pid: 504, name: "Photos", path: "/System/Applications/Photos.app"),
        BoostApp(id: "com.apple.Terminal", pid: 505, name: "Terminal", path: "/System/Applications/Utilities/Terminal.app"),
    ]

    static func world(front: pid_t? = 505, audible: Set<pid_t> = [], energy: Energy = Energy(capabilities: "lowpowermode")) -> BoostModel.World {
        BoostModel.World(apps: { apps }, front: { front }, family: { [$0.pid] }, apply: { _, _ in true }, lift: { _, _ in }, audible: { audible },
                         started: { _ in 1 }, guardFrozen: { _ in }, energy: energy, energyMode: { .automatic }, setEnergy: { _ in true },
                         observe: { _ in {} })
    }

    private static func scene(_ name: String, audible: Set<pid_t> = [], energy: Energy = Energy(capabilities: "lowpowermode"),
                              setup: @escaping @MainActor @Sendable (BoostModel) -> Void = { _ in }) -> Scene {
        let real = BoostModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = BoostModel(context: context, world: world(audible: audible, energy: energy), isLive: false, userName: "jexnator")
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("boost"),
        scene("boost-on", audible: [503], energy: Energy(capabilities: "powermode")) { model in
            model.setRule(.freeze, for: apps[3])
            model.setRule(.free, for: apps[1])
            model.setOn(true)
        },
    ]
}
#endif
