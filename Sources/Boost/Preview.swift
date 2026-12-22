#if DEBUG
import BoostCore
import FansCore
import Foundation
import ModuleKit
import SwiftUI
import ToolsCore

/// Boost with invented apps and nothing behind it, for screenshots. Debug builds only.
@MainActor
public enum BoostPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    /// Apps that exist on every Mac, so their icons are real.
    static let apps = [
        BoostApp(bundle: "com.apple.QuickTimePlayerX", pid: 505, name: "QuickTime Player", path: "/System/Applications/QuickTime Player.app"),
        BoostApp(bundle: "com.apple.finder", pid: 500, name: "Finder", path: "/System/Library/CoreServices/Finder.app"),
        BoostApp(bundle: "com.apple.mail", pid: 502, name: "Mail", path: "/System/Applications/Mail.app"),
        BoostApp(bundle: "com.apple.Music", pid: 503, name: "Music", path: "/System/Applications/Music.app"),
        BoostApp(bundle: "com.apple.Photos", pid: 504, name: "Photos", path: "/System/Applications/Photos.app"),
        BoostApp(bundle: "com.apple.Safari", pid: 501, name: "Safari", path: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"),
        BoostApp(bundle: "app.nimbus.sync", pid: 506, name: "Nimbus Sync", path: "/System/Applications/Utilities/Migration Assistant.app", isInMenuBar: true),
        BoostApp(bundle: "app.keymap", pid: 507, name: "Keymap", path: "/System/Applications/Utilities/VoiceOver Utility.app", isInMenuBar: true),
    ]

    /// A Mac on which Safari and Photos are busy behind the back of the app in front.
    nonisolated static let busy = CoreLoad(count: 8, busy: 6.9, families: [505: 2.4, 501: 1.9, 504: 1.2, 503: 0.1, 506: 0.6])
    /// The same Mac with the boost on.
    nonisolated static let freed = CoreLoad(count: 8, busy: 4.5, families: [505: 3.3, 501: 0, 504: 0, 503: 0.1, 506: 0.6])

    static func world(front: pid_t? = 505, audible: Set<pid_t> = [], gatekeepers: Set<pid_t> = [], energy: Energy = Energy(capabilities: "lowpowermode"),
                      hasFans: Bool = true, load: @escaping @Sendable () -> CoreLoad? = { busy }) -> BoostModel.World {
        BoostModel.World(apps: { apps }, front: { front }, families: { heads in Dictionary(uniqueKeysWithValues: heads.map { ($0.pid, [$0.pid]) }) },
                         apply: { _, _ in true }, lift: { _, _ in }, audible: { audible }, gatekeepers: { gatekeepers }, started: { _ in 1 }, guardFrozen: { _ in },
                         measure: { _ in load() }, energy: energy, energyProfile: { [:] }, isSaving: { false }, setEnergy: { _ in true },
                         hasFans: hasFans, connectFans: { _ in HelperLine(send: { _ in FanReport(state: .held) }, close: {}) }, observe: { _ in {} })
    }

    private static func scene(_ name: String, world: @escaping @MainActor @Sendable () -> BoostModel.World,
                              setup: @escaping @MainActor @Sendable (BoostModel) -> Void = { _ in }) -> Scene {
        let real = BoostModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = BoostModel(context: context, world: world(), isLive: false, userName: "jexnator")
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("boost", world: { world() }),
        scene("boost-on", world: {
            let isFreed = Flag()
            var on = world(audible: [503], energy: Energy(capabilities: "powermode")) { isFreed.value ? freed : busy }
            on.apply = { _, _ in
                isFreed.value = true
                return true
            }
            return on
        }, setup: boost),
        scene("boost-first", world: { world { nil } }),
    ]

    /// Switches the boost on once the load before it is known, as it is when somebody looks first.
    private static func boost(_ model: BoostModel) {
        model.setRule(.freeze, for: apps[4])
        model.setWantsAir(true)
        Task {
            while model.cores == nil { await Task.yield() }
            model.setOn(true)
        }
    }

    private final class Flag: @unchecked Sendable { var value = false }
}
#endif
