#if DEBUG
import Foundation
import ModuleKit
import ToolsCore

/// The tools with nothing behind them, for screenshots. Debug builds only.
@MainActor
public enum ToolsPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    /// A world in which every switch works and nothing happens.
    static func world(volumes: [String] = []) -> ToolsModel.World {
        ToolsModel.World(hold: { _ in true }, release: {}, lockMicrophone: { _ in },
                         volumes: { volumes.map { Volume(url: URL(fileURLWithPath: "/Volumes/\($0)"), name: $0) } },
                         eject: { _ in true }, isDark: { false }, setDark: { _ in true },
                         power: { [.charger: [.powernap: true, .womp: true]] }, setPower: { _, _ in true },
                         bluetooth: (true, { true }, { _ in }), canTakeKeys: { true },
                         now: { Date(timeIntervalSince1970: 1_797_775_200) })
    }

    private static func scene(_ name: String, volumes: [String] = [], setup: @escaping @MainActor @Sendable (ToolsModel) -> Void = { _ in }) -> Scene {
        let real = ToolsModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = ToolsModel(context: context, world: world(volumes: volumes), isLive: false, userName: "jexnator")
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("tools", volumes: ["Backup", "Field Drive"]),
        scene("tools-active", volumes: ["Backup"]) { model in
            model.stayAwake(true, minutes: 90)
            model.lockMicrophone(true)
        },
    ]
}
#endif
