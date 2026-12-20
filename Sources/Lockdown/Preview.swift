#if DEBUG
import LockdownCore
import ModuleKit

/// A lockdown that touches nothing, for screenshots. Debug builds only.
@MainActor
public enum LockdownPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    static func world() -> LockdownModel.World {
        LockdownModel.World(lockScreen: {}, mute: {}, clearClipboard: {},
                            apps: { [LockApp(id: "com.apple.mail", name: "Mail", path: "/System/Applications/Mail.app"),
                                     LockApp(id: "com.apple.Notes", name: "Notes", path: "/System/Applications/Notes.app")] },
                            quit: { _, _ in }, eject: {}, bluetooth: (true, { true }, { _ in }),
                            helper: { call in LockdownCall.Reply(shield: ShieldReport(isUp: call == .block), wifi: call == .wifi(false) ? false : true) },
                            authenticate: { _ in true })
    }

    private static func scene(_ name: String, setup: @escaping @MainActor @Sendable (LockdownModel) -> Void = { _ in }) -> Scene {
        let real = LockdownModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = LockdownModel(context: context, world: world(), isLive: false)
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("lockdown") { $0.setQuits(LockApp(id: "com.apple.mail", name: "Mail", path: "/System/Applications/Mail.app"), true) },
        scene("lockdown-sealed") { $0.seal() },
    ]
}
#endif
