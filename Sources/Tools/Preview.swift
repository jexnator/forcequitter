#if DEBUG
import Foundation
import ModuleKit
import SwiftUI
import ToolsCore

/// The tools with nothing behind them, for screenshots. Debug builds only.
@MainActor
public enum ToolsPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    private static let now = Date(timeIntervalSince1970: 1_797_775_200)
    private static let build = Companion(id: 70, name: "npm run build", path: "/System/Applications/Utilities/Terminal.app", since: now.addingTimeInterval(-760), place: "Terminal")
    private static let companions = [build, Companion(id: 71, name: "rsync", path: "/System/Applications/Utilities/Terminal.app", since: now.addingTimeInterval(-7_500), place: "Terminal")]
        + [("Calendar", "Calendar"), ("Mail", "Mail"), ("Music", "Music"), ("Notes", "Notes"), ("Preview", "Preview")].enumerated().map { index, app in
            Companion(id: pid_t(80 + index), name: app.0, path: "/System/Applications/\(app.1).app")
        }

    /// A world in which every switch works and nothing happens.
    static func world(volumes: [String] = []) -> ToolsModel.World {
        ToolsModel.World(hold: { _ in true }, release: {}, hasLid: true, companions: { companions }, onEnd: { _, _ in {} }, cover: { {} },
                         volumes: { volumes.map { Volume(url: URL(fileURLWithPath: "/Volumes/\($0)"), name: $0) } },
                         eject: { _ in false }, users: { _ in [Patron(id: 84, name: "Preview", path: "/System/Applications/Preview.app")] }, quit: { _ in },
                         isDark: { false }, setDark: { _ in true }, watch: { _ in {} },
                         power: { [.charger: [.powernap: true, .womp: true]] }, setPower: { _, _ in true },
                         bluetooth: (true, { true }, { _ in }), canTakeKeys: { true }, askForKeys: {}, keysAreSecret: { false }, openSettings: { _ in },
                         now: { now })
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
        scene("tools-apps") { $0.toggleCompanions() },
        scene("tools-active", volumes: ["Backup"]) { model in
            model.stayAwake(with: build)
            model.present(true)
        },
    ]

    /// The black screen of clean mode while the left Command key is down.
    public static var sign: some View {
        let lock = CleanMode.Lock()
        lock.grip.modifiers(0x100008)
        return CleanMode.Sign(lock: lock)
    }
}
#endif
