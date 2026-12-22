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

    nonisolated private static let now = 1_800_000_000, day = 86_400
    nonisolated private static let home = URL(fileURLWithPath: "/Users/jexnator")

    // MARK: What a scan finds

    nonisolated private static func size(_ megabytes: Double) -> Int64 { Int64(megabytes * 1_000_000) }

    /// Something below the home folder: its place is the folder it lies in, unless something else says more.
    nonisolated private static func junk(_ path: String, _ megabytes: Double, title: String? = nil, place: String? = nil, last: LastUse? = nil, warning: String? = nil, owner: Owner? = nil,
                                         twin: Int? = nil, with others: Int = 0) -> Junk {
        let url = home.appending(path: path), folder = (path as NSString).deletingLastPathComponent
        return Junk(url: url, urls: [url] + (0..<others).map { home.appending(path: "Library/Leftover \($0)") }, title: title, place: place ?? (folder.isEmpty ? "Home folder" : folder),
                    bytes: size(megabytes), last: last, warning: warning, owner: owner, twin: twin)
    }

    nonisolated private static func opened(_ days: Int) -> LastUse { .opened(now - days * day) }
    nonisolated private static func changed(_ days: Int) -> LastUse { .changed(now - days * day) }

    nonisolated private static func app(_ name: String, _ identifier: String, _ version: String, _ stand: String) -> AppBundle {
        AppBundle(url: URL(fileURLWithPath: "/System/Applications/\(stand).app"), name: name, identifier: identifier, version: version)
    }

    nonisolated private static let apps = [
        app("Paper Notes", "ch.paper.notes", "8.0.2", "Notes"), app("Shell Desk", "com.shelldesk.app", "3.4", "Utilities/Terminal"),
        app("Tune Box", "io.tunebox.player", "1.12", "Music"), app("Week Plan", "com.weekplan.mac", "5.1", "Calendar"), app("Film Room", "com.filmroom.studio", "2.3", "Photo Booth"),
    ]
    nonisolated private static let sizes: [Double] = [412, 3_100, 96, 58, 3_400]
    nonisolated private static let openings: [Int?] = [2, 251, 420, nil, 430]
    /// It came from the App Store, so it belongs to the whole Mac.
    nonisolated private static let foreign = apps[4]

    nonisolated private static let finds: [(Shelf, [Pile])] = [
        (.trash, [pile(.trash, [junk(".Trash/Holiday cut 2.mov", 1_640, last: .thrown(now - 3 * day)), junk(".Trash/Old invoices.zip", 212, last: .thrown(now - 21 * day)),
                                junk(".Trash/Screen Recording.mov", 148, last: .thrown(now - 40 * day))])]),
        (.junk, [
            pile(.caches, [junk("Library/Caches/com.shelldesk.app", 1_240, title: "Shell Desk", owner: .app(apps[1])), junk("Library/Caches/com.weekplan.mac", 860, title: "Week Plan", owner: .app(apps[3])),
                           junk("Library/Caches/io.tunebox.player", 610, title: "Tune Box", warning: "May hold music for offline use", owner: .app(apps[2])),
                           junk("Library/Caches/Huddle", 188, owner: .folder("Huddle"))]),
            pile(.updates, [junk("Library/iTunes/iPhone Software Updates/iPhone_26.1_Restore.ipsw", 8_900)]),
            pile(.logs, [junk("Library/Logs/DiagnosticReports", 96, title: "Crash reports", place: "Library/Logs", last: changed(40))]),
            pile(.inUse, [junk("Library/Caches/ch.paper.notes", 1_120, title: "Paper Notes", owner: .app(apps[0]))]),
        ]),
        (.apps, [
            pile(.unused, [junk("Applications/Shell Desk.app", 5_250, title: "Shell Desk", last: opened(251), owner: .app(apps[1]), with: 4),
                           junk("Applications/Tune Box.app", 96, title: "Tune Box", last: opened(420), owner: .app(apps[2]), with: 1)]),
            pile(.orphans, [junk("Library/Application Support/Lanternfish", 740, place: "com.lanternfish.mac", last: changed(300), with: 3),
                            junk("Library/Application Support/Keymap", 12, place: "org.keymap.app", last: changed(700))]),
            pile(.others, [junk("Applications/Film Room.app", 4_300, title: "Film Room", last: opened(430), owner: .app(foreign), with: 2)]),
        ]),
        (.installers, [pile(.installers, [junk("Downloads/Paper Notes 8.0.dmg", 412, last: changed(33)), junk("Downloads/PrintPilot.pkg", 208, last: opened(190)),
                                          junk("Desktop/Tune Box.dmg", 96, last: opened(6))])]),
        (.duplicates, [pile(.duplicates, [
            junk("Movies/Trip/Lake.mov", 1_920, last: opened(90), twin: 0), junk("Downloads/Lake.mov", 1_920, last: changed(88), twin: 0),
            junk("Documents/Taxes/Statement 2024.pdf", 14, last: opened(20), twin: 1), junk("Documents/Statement 2024.pdf", 14, last: opened(300), twin: 1),
            junk("Downloads/Statement 2024 (1).pdf", 14, last: changed(301), twin: 1),
        ])]),
        (.files, [
            pile(.backups, [junk("Library/Application Support/MobileSync/Backup/00008110", 21_400, title: "Adas iPhone", place: "iPhone 13", last: changed(610))]),
            pile(.downloads, [junk("Downloads/Field recordings", 2_300, last: changed(260)), junk("Downloads/Fonts 2023.zip", 640, last: changed(800))]),
            pile(.old, [junk("backup-2024.dmg", 3_800, last: opened(790)), junk("Movies/Wedding raw.mov", 3_100, last: opened(1_100))]),
            pile(.large, [junk("Movies/Trip/Hike.mov", 2_450, last: opened(12))]),
        ]),
        (.developer, [
            pile(.xcode, [junk("Library/Developer/Xcode/DerivedData/Lanternfish-bhcyvwprae", 3_100, title: "Lanternfish"), junk("Library/Developer/Xcode/DerivedData/Paperboat-ezkfhdmtqs", 1_300, title: "Paperboat")]),
            pile(.packages, [junk("Library/Caches/Homebrew", 1_900), junk(".npm/_cacache", 800, title: "npm"), junk("Library/Caches/pnpm", 400)]),
            pile(.projects, [junk("code/lantern-site/node_modules", 870, title: "lantern-site", place: "node_modules", last: changed(140)),
                             junk("code/paper-boats/target", 620, title: "paper-boats", place: "target", last: changed(95))]),
            pile(.docker, [junk("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", 16_000)]),
        ]),
    ]

    nonisolated private static func pile(_ kind: Kind, _ items: [Junk]) -> Pile { Pile(kind: kind, items: items, roots: [home]) }

    // MARK: Where the room went

    private static func folder(_ name: String, _ gigabytes: Double, _ children: [Node] = []) -> Node {
        Node(name: name, isFolder: true, bytes: size(gigabytes * 1_000), children: children)
    }

    /// A home folder as they are: movies, a Library that grew, projects, and the cloud folders
    /// a look stays out of.
    private static var map: SpaceMap {
        let library = folder("Library", 61.8, [
            folder("Developer", 24.1), folder("Application Support", 18.6), folder("Containers", 9.9), folder("Caches", 5.4), folder("Mail", 3.2),
            Node(name: "CloudStorage", isFolder: true, isCloud: true), Node(name: "Mobile Documents", isFolder: true, isCloud: true),
        ])
        let root = folder("jexnator", 212.4, [
            folder("Movies", 71.3, [folder("Trip", 40)]), library, folder("Pictures", 34.0), folder("code", 22.7), folder("Documents", 11.2), folder("Downloads", 6.4),
            Node(name: "backup-2024.dmg", isFolder: false, bytes: 3_800_000_000), folder("Music", 0.9),
        ])
        return SpaceMap(root: root, location: home, entries: 1_284_506, clouds: ["Library/CloudStorage", "Library/Mobile Documents"])
    }

    nonisolated private static func leftover(_ path: String, _ megabytes: Double, isSystemWide: Bool = false) -> Leftover {
        let url = URL(fileURLWithPath: (isSystemWide ? "/Library/" : home.path + "/Library/") + path)
        return Leftover(url: url, place: url.deletingLastPathComponent().path.components(separatedBy: "/Library/").last ?? "", bytes: size(megabytes), isSystemWide: isSystemWide)
    }

    nonisolated private static let left = [
        leftover("Application Support/ShellDesk/Shell-Desk", 1_840), leftover("Caches/com.shelldesk.app", 310), leftover("Saved Application State/com.shelldesk.app.savedState", 2.1),
        leftover("Preferences/com.shelldesk.app.plist", 0.02), leftover("LaunchDaemons/com.shelldesk.app.helper.plist", 0.004, isSystemWide: true),
    ]

    // MARK: Scenes

    /// - Parameters:
    ///   - isOpen: Full Disk Access is on.
    ///   - shelves: How many of the shelves a scan gets to before it hangs; nil for all of them.
    ///   - hangs: Taking something away does not come to an end.
    private static func scene(_ name: String, isOpen: Bool = true, shelves: Int? = nil, hangs: Bool = false, finds: [(Shelf, [Pile])] = finds,
                              prepare: @escaping @MainActor @Sendable (StorageModel) async -> Void) -> Scene {
        let real = StorageModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            // Read here, on the main actor; the world asks for it from other threads.
            let map = map, isGone = Flag()
            var world = StorageModel.World()
            world.home = home
            world.appFolders = [URL(fileURLWithPath: "/System/Applications"), URL(fileURLWithPath: "/System/Applications/Utilities")]
            world.now = { now }
            world.isWholeDiskOpen = { isOpen }
            world.volume = { _ in (494_380_000_000, 194_650_000_000) }
            world.running = { [(apps[0].identifier, apps[0].name)] }
            world.observe = { _ in {} }
            world.scan = { _, _, _, tell in
                tell(.progress(Headway(entries: 412_380, bytes: size(96_000), place: "Library/Containers")))
                for (shelf, piles) in finds.prefix(shelves ?? finds.count) { tell(.found(shelf, piles)) }
                if shelves != nil { DispatchSemaphore(value: 0).wait() }
                tell(.mapped(map))
            }
            world.look = { _, _, _, _ in map }
            world.apps = { _ in apps.filter { $0 != foreign || !isGone.isSet }.sorted { $0.name < $1.name } }
            world.stamp = { _ in [isGone.isSet ? 1 : 0] }
            world.isOurs = { $0 != foreign.url }
            // Whoever is shown it in the Finder throws it away there.
            world.reveal = { if $0 == foreign.url { isGone.set() } }
            world.lastOpened = { url in apps.firstIndex { $0.url == url }.flatMap { openings[$0] }.map { now - $0 * day } }
            world.size = { url, _ in apps.firstIndex { $0.url == url }.map { size(sizes[$0]) } ?? 0 }
            world.leftovers = { app, _, _, _ in app == foreign ? [leftover("Containers/com.filmroom.studio", 880), leftover("Application Scripts/com.filmroom.studio", 0.02)] : left }
            world.isThere = { _ in true }
            world.remove = { urls, way, _ in
                if hangs { DispatchSemaphore(value: 0).wait() }
                return Remover.Result(moved: way == .trash ? urls.map { Remover.Moved(from: $0, to: home.appending(path: ".Trash/\($0.lastPathComponent)")) } : [])
            }
            world.unload = { _ in }
            let model = StorageModel(context: context, world: world)
            Task { await prepare(model) }
            return model
        })
    }

    /// The scan, which answers on another thread, is through.
    private static func scan(_ model: StorageModel) async {
        model.sweep.start()
        await until { model.sweep.stage == .found }
    }

    private static func until(_ isTrue: () -> Bool) async {
        while !isTrue() { await Task.yield() }
    }

    private static func look(_ model: StorageModel) async {
        model.visit("space")
        model.atlas.look(at: home)
        await until { model.atlas.map != nil }
    }

    /// An app is picked and what it left behind is found.
    private static func choose(_ model: StorageModel, _ app: AppBundle = apps[1]) async {
        model.visit("apps" + app.url.path)
        await until { model.uninstaller.chosen != nil && !model.uninstaller.isLookingForLeftovers }
    }

    public static let scenes: [Scene] = [
        scene("storage") { await scan($0) },
        scene("storage-start") { _ in },
        scene("storage-again") { $0.ground.change { $0.last = .init(bytes: size(10_300), time: now - 15 * day) } },
        scene("storage-shut", isOpen: false) { _ in },
        scene("storage-scanning", shelves: 3) { $0.sweep.start() },
        scene("storage-nothing", finds: finds.map { ($0.0, []) }) { await scan($0) },
        scene("storage-junk") { model in
            await scan(model)
            model.sweep.open(.junk)
        },
        scene("storage-developer") { model in
            await scan(model)
            model.sweep.open(.developer)
        },
        scene("storage-unused") { model in
            await scan(model)
            model.sweep.open(.apps)
        },
        scene("storage-files") { model in
            await scan(model)
            model.sweep.open(.files)
            model.sweep.toggle(model.sweep.finds[.files]![2])
        },
        scene("storage-duplicates") { model in
            await scan(model)
            model.sweep.open(.duplicates)
            model.sweep.toggle(model.sweep.finds[.duplicates]![0])
        },
        scene("storage-armed") { model in
            await scan(model)
            model.sweep.toggle(.trash)
            model.sweep.clean()
        },
        scene("storage-cleaning", hangs: true) { model in
            await scan(model)
            model.sweep.clean()
        },
        scene("storage-done") { model in
            await scan(model)
            model.sweep.toggle(.installers)
            model.sweep.clean()
        },
        scene("storage-space") { await look($0) },
        scene("storage-library") { model in
            await look(model)
            if let library = model.atlas.shown?.children.first(where: { $0.name == "Library" }) { model.atlas.enter(library) }
        },
        scene("storage-trashed") { model in
            await look(model)
            if let file = model.atlas.shown?.children.first(where: { !$0.isFolder }) { model.atlas.trash(file) }
        },
        scene("storage-list") { model in
            model.uninstaller.sort(by: .used)
            model.visit("apps")
        },
        scene("storage-apps") { await choose($0) },
        scene("storage-foreign") { await choose($0, foreign) },
        scene("storage-farewell") { model in
            await choose(model, foreign)
            model.uninstaller.uninstall()
            model.ground.hush()
            model.visit("apps")
        },
        scene("storage-uninstalled") { model in
            await choose(model)
            model.uninstaller.uninstall()
        },
    ]
}
#endif
