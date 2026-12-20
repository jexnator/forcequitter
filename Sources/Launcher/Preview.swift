#if DEBUG
import LauncherCore
import ModuleKit

/// The launcher with a fixed set of apps and files, for screenshots. Debug builds only.
@MainActor
public enum LauncherPreview {
    private final class Silent: FileSearching {
        func start(_ text: String) {}
        func stop() {}
    }

    /// Apps that ship with every Mac, and invented documents.
    public static let manifest: ModuleManifest = {
        let real = LauncherModule.manifest
        let apps = ["Calculator", "Calendar", "Mail", "Music", "Notes", "Photos", "Preview", "System Settings", "TextEdit"].map {
            Hit(path: "/System/Applications/\($0).app", name: $0, kind: .app)
        }
        return ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary, placement: real.placement) { context in
            LauncherModel(context: context, world: .init(apps: { apps }, search: { _ in Silent() }, open: { _ in }, copy: { _ in }))
        }
    }()
}
#endif
