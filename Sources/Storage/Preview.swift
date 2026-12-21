#if DEBUG
import Foundation
import ModuleKit
import StorageCore

/// A disk that exists on paper only, for screenshots. Debug builds only.
@MainActor
public enum StoragePreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    private static let gigabyte: Int64 = 1_000_000_000

    private static func folder(_ name: String, _ gigabytes: Double, _ children: [Node] = []) -> Node {
        Node(name: name, isFolder: true, bytes: Int64(gigabytes * Double(gigabyte)), children: children)
    }

    /// A home folder as they are: movies, a Library that grew, projects, and the cloud folders
    /// a look stays out of.
    private static var home: SpaceMap {
        let library = folder("Library", 61.8, [
            folder("Developer", 24.1), folder("Application Support", 18.6), folder("Containers", 9.9), folder("Caches", 5.4), folder("Mail", 3.2),
            Node(name: "CloudStorage", isFolder: true, isCloud: true), Node(name: "Mobile Documents", isFolder: true, isCloud: true),
        ])
        let root = folder("jexnator", 212.4, [
            folder("Movies", 71.3), library, folder("Pictures", 34.0), folder("code", 22.7), folder("Documents", 11.2), folder("Downloads", 6.4),
            Node(name: "backup-2024.dmg", isFolder: false, bytes: 3_800_000_000), folder("Music", 0.9),
        ])
        return SpaceMap(root: root, location: URL(fileURLWithPath: "/Users/jexnator"), entries: 1_284_506, clouds: ["Library/CloudStorage", "Library/Mobile Documents"])
    }

    private static func pile(_ id: String, _ items: [(String, Double)]) -> Pile? {
        Cleaner.sources.first { $0.id == id }.map { source in
            Pile(source: source, items: items.map { Junk(url: URL(fileURLWithPath: "/Users/jexnator/Library/\($0.0)"), bytes: Int64($0.1 * Double(gigabyte))) })
        }
    }

    private static let piles = [
        pile("xcode", [("Forcequitter-gqrmxnbtkd", 4.2), ("Lanternfish-bhcyvwprae", 3.1), ("Paperboat-ezkfhdmtqs", 1.3)]),
        pile("packages", [("Homebrew", 1.9), ("_cacache", 0.8), ("pnpm", 0.4)]),
        pile("caches", [("com.spotify.client", 0.93), ("ms-playwright", 0.55), ("com.googlecode.iterm2", 0.41), ("com.tinyspeck.slackmacgap", 0.2)]),
        pile("simulators", [("iOS 26.1", 5.8)]),
        pile("docker", [("Docker.raw", 16.0)]),
    ].compactMap { $0 }

    private static let apps = [
        AppBundle(url: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"), name: "Shell Desk", identifier: "com.shelldesk.app", version: "3.4"),
        AppBundle(url: URL(fileURLWithPath: "/System/Applications/Notes.app"), name: "Paper Notes", identifier: "ch.paper.notes", version: "8.0.2"),
        AppBundle(url: URL(fileURLWithPath: "/System/Applications/Music.app"), name: "Tune Box", identifier: "io.tunebox.player", version: "1.12"),
        AppBundle(url: URL(fileURLWithPath: "/System/Applications/Calendar.app"), name: "Week Plan", identifier: "com.weekplan.mac", version: "5.1"),
    ]

    private static func leftover(_ path: String, _ megabytes: Double, isSystemWide: Bool = false) -> Leftover {
        let url = URL(fileURLWithPath: (isSystemWide ? "/Library/" : "/Users/jexnator/Library/") + path)
        return Leftover(url: url, place: url.deletingLastPathComponent().path.components(separatedBy: "/Library/").last ?? "", bytes: Int64(megabytes * 1_000_000), isSystemWide: isSystemWide)
    }

    /// - Parameter isOpen: Full Disk Access is on.
    private static func scene(_ name: String, isOpen: Bool = true, prepare: @escaping @MainActor @Sendable (StorageModel) -> Void) -> Scene {
        let real = StorageModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            // Read here, on the main actor; the world asks for them from other threads.
            let home = home, piles = piles, apps = apps
            let left = [leftover("Application Support/ShellDesk/Shell-Desk", 1_840), leftover("Caches/com.shelldesk.app", 310),
                        leftover("Saved Application State/com.shelldesk.app.savedState", 2.1), leftover("Preferences/com.shelldesk.app.plist", 0.02),
                        leftover("LaunchDaemons/com.shelldesk.app.helper.plist", 0.004, isSystemWide: true)]
            var world = StorageModel.World()
            world.home = URL(fileURLWithPath: "/Users/jexnator")
            world.isWholeDiskOpen = { isOpen }
            world.volume = { _ in (494_380_000_000, 194_650_000_000) }
            world.running = { [] }
            world.remove = { _, _, _ in [] }
            world.scan = { _, _, _, _ in home }
            world.survey = { _, _, _ in piles }
            world.apps = { _ in apps }
            world.size = { url, _ in [3_100_000_000, 412_000_000, 96_000_000, 58_000_000][apps.firstIndex { $0.url == url } ?? 3] }
            world.leftovers = { _, _, _, _ in left }
            let model = StorageModel(context: context, world: world)
            prepare(model)
            return model
        })
    }

    /// Goes into the Library as soon as the look, which answers on another thread, is there.
    private static func openLibrary(of model: StorageModel) {
        Task { @MainActor in
            while model.map == nil { await Task.yield() }
            if let library = model.shown?.children.first(where: { $0.name == "Library" }) { model.enter(library) }
        }
    }

    public static let scenes: [Scene] = [
        scene("storage") { $0.look(at: $0.homeFolder) },
        scene("storage-library") { model in
            model.look(at: model.homeFolder)
            openLibrary(of: model)
        },
        scene("storage-start") { _ in },
        scene("storage-shut", isOpen: false) { _ in },
        scene("storage-clean") { model in
            model.area = .clean
            model.lookForJunk()
            model.toggleOpen(piles[0])
        },
        scene("storage-apps") { model in
            model.scope = "apps"
            model.choose(apps[0])
        },
    ]
}
#endif
