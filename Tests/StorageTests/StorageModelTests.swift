import ForcequitterKit
import Foundation
import Testing
@testable import ModuleKit
@testable import Storage
@testable import StorageCore

/// A home folder that exists only for one test, with a Trash of its own, and a record of what
/// was asked of the world.
@MainActor
private final class Desk {
    final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    nonisolated static let now = 1_800_000_000, day = 86_400

    let root: URL
    /// What is open. Whoever asked to be told is, when that changes.
    var running: [(identifier: String, name: String)] = [] { didSet { onApps?() } }
    var onApps: (@MainActor () -> Void)?
    /// Full Disk Access is on.
    var isOpen = true
    var revealed: [String] = []
    var quit: [String] = []
    var settingsOpened = 0
    /// What the next scan finds, shelf by shelf; nil for what really lies in this home folder.
    let finds = Box<[(Shelf, [Pile])]?>(nil)
    /// While set, a scan waits here after its first shelf, and taking away waits before each thing.
    let scanGate = Box<DispatchSemaphore?>(nil), removeGate = Box<DispatchSemaphore?>(nil)
    /// What was taken away, by name, and which way.
    let removed = Box<[String]>([])
    /// Names that stay whatever is asked: as if macOS held them.
    let held = Box<Set<String>>([])
    /// Jobs that were taken out of launchd.
    let unloaded = Box<[String]>([])

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "home/.Trash"), withIntermediateDirectories: true)
        root = Disk.real(folder)
    }

    var home: URL { root.appending(path: "home") }

    func isThere(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appending(path: path).path) }

    @discardableResult
    func file(_ path: String, kilobytes: Int = 4) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: kilobytes * 1024).write(to: url)
        return url
    }

    @discardableResult
    func app(_ name: String, _ identifier: String, megabytes: Int = 2) throws -> AppBundle {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundleShortVersionString": "1.0"], format: .xml, options: 0)
        let bundle = root.appending(path: "Applications/\(name).app"), url = bundle.appending(path: "Contents/Info.plist")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try plist.write(to: url)
        try file("Applications/\(name).app/Contents/MacOS/\(name)", kilobytes: megabytes * 1024)
        return AppBundle(url: bundle, name: name, identifier: identifier, version: "1.0")
    }

    /// Something in the home folder that a scan finds.
    func junk(_ path: String, _ kilobytes: Int, last: LastUse? = nil, warning: String? = nil, owner: Owner? = nil, twin: Int? = nil) throws -> Junk {
        try Junk(url: file("home/" + path, kilobytes: kilobytes), place: (path as NSString).deletingLastPathComponent, bytes: Int64(kilobytes) * 1024, last: last, warning: warning, owner: owner, twin: twin)
    }

    func pile(_ kind: Kind, _ items: [Junk]) -> Pile { Pile(kind: kind, items: items, roots: [home]) }

    /// Something of everything, for tests that are not about what a scan finds but what comes of it.
    func fill() throws {
        let maker = try app("Maker", "com.maker.app", megabytes: 3), agent = home.appending(path: "Library/LaunchAgents/com.maker.app.agent.plist")
        let data = try file("home/Library/Application Support/Maker/data.db", kilobytes: 500).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.maker.app.agent", "ProgramArguments": ["/usr/bin/true"]], format: .xml, options: 0).write(to: agent)
        let unused = Junk(url: maker.url, urls: [maker.url, data, agent], title: "Maker", place: "Applications", bytes: 3_500 * 1024, last: .opened(Self.now - 300 * Self.day), owner: .app(maker))
        finds.value = try [
            (.trash, [Pile(kind: .trash, items: [junk(".Trash/old.mov", 2_000, last: .thrown(Self.now - 9 * Self.day)), junk(".Trash/older.zip", 1_000)], roots: [home.appending(path: ".Trash")])]),
            (.junk, [
                pile(.caches, [junk("Library/Caches/com.closed.app", 4_000, owner: .folder("com.closed.app")), junk("Library/Caches/io.tunes", 2_500, warning: "May hold music for offline use")]),
                pile(.logs, [junk("Library/Logs/old.log", 1_000)]), pile(.inUse, [junk("Library/Caches/com.open.app", 6_000)]),
            ]),
            (.apps, [Pile(kind: .unused, items: [unused], roots: [root.appending(path: "Applications"), home.appending(path: "Library")])]),
            (.installers, [pile(.installers, [junk("Downloads/Maker.dmg", 5_000), junk("Desktop/Other.pkg", 1_000)])]),
            (.duplicates, [pile(.duplicates, [junk("Movies/lake.mov", 3_000, twin: 0), junk("Downloads/lake.mov", 3_000, twin: 0), junk("Desktop/lake.mov", 3_000, twin: 0),
                                              junk("Documents/plan.pdf", 1_000, twin: 1), junk("Downloads/plan.pdf", 1_000, twin: 1)])]),
            (.files, []),
            (.developer, [pile(.xcode, [junk("Library/Developer/Xcode/DerivedData/App-abc", 3_000)])]),
        ]
    }

    var world: StorageModel.World {
        var world = StorageModel.World()
        world.home = home
        world.disk = root
        world.appFolders = [root.appending(path: "Applications")]
        world.systemLibrary = root.appending(path: "System")
        world.now = { Self.now }
        world.isWholeDiskOpen = { self.isOpen }
        world.volume = { _ in (500_000_000_000, 200_000_000_000) }
        world.running = { self.running }
        world.isKnown = { _ in false }
        world.observe = { changed in
            self.onApps = changed
            return { self.onApps = nil }
        }
        world.quit = { self.quit.append($0) }
        world.reveal = { self.revealed.append($0.lastPathComponent) }
        world.openSettings = { self.settingsOpened += 1 }
        world.lastOpened = { _ in nil }
        let finds = finds, scanGate = scanGate, removeGate = removeGate, removed = removed, held = held, unloaded = unloaded, home = home
        world.scan = { subject, now, isCancelled, tell in
            guard let shelves = finds.value else { return Scan.run(subject, now: now, isCancelled: isCancelled, tell: tell) }
            tell(.progress(Headway(entries: 1_234, bytes: 5_000_000, place: "Library/Caches")))
            for (index, (shelf, piles)) in shelves.enumerated() where !isCancelled() {
                tell(.found(shelf, piles))
                if index == 0 { scanGate.value?.wait() }
            }
        }
        world.unload = { label in unloaded.value.append(label) }
        // Really taken away, but never by way of the Trash of whoever runs the tests.
        world.remove = { urls, way, roots in
            removeGate.value?.wait()
            var result = Remover.Result()
            for url in urls {
                let name = url.lastPathComponent
                guard !held.value.contains(name), Remover.isAllowed(url, within: roots, home: home) else {
                    result.stayed.append(url)
                    continue
                }
                removed.value.append("\(way.rawValue): \(name)")
                guard way == .trash else {
                    result.stayed += Remover.remove([url], way: .forGood, within: roots, home: home).stayed
                    continue
                }
                var place = home.appending(path: ".Trash/\(name)")
                if FileManager.default.fileExists(atPath: place.path) { place = home.appending(path: ".Trash/\(UUID().uuidString) \(name)") }
                do {
                    try FileManager.default.moveItem(at: url, to: place)
                    result.moved.append(.init(from: url, to: place))
                } catch { result.stayed.append(url) }
            }
            return result
        }
        return world
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
private func model(_ desk: Desk) -> (StorageModel, ModuleContext) {
    let context = ModuleContext(host: ModuleHost(root: .off), directory: desk.root.appending(path: "settings"), pulse: Pulse(), name: "Storage")
    return (StorageModel(context: context, world: desk.world), context)
}

/// Another one on the same folders, as if the app had been started anew.
@MainActor
private func fresh(_ desk: Desk) -> StorageModel { model(desk).0 }

private extension ModuleContext {
    /// What the module is at, apart from noticing which apps are open for as long as somebody looks.
    var work: [String] { notes.filter { $0 != noticesApps } }
}

private let noticesApps = "Notices when an app opens or quits"

@MainActor
private func settle(_ condition: () -> Bool) async {
    for _ in 0..<800 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
}

/// A model on a home folder with something of everything, after one scan.
@MainActor
private func scanned(_ desk: Desk) async throws -> (StorageModel, ModuleContext) {
    try desk.fill()
    let (model, context) = model(desk)
    model.start()
    model.attention(true)
    model.sweep.start()
    await settle { model.sweep.stage == .found }
    return (model, context)
}

@MainActor
@Suite(.serialized)
struct StorageAccessTests {
    @Test func nothingIsLookedAtUntilSomebodyAsks() async throws {
        let desk = try Desk(), (model, context) = model(desk)
        defer { desk.remove() }
        try desk.fill()
        model.start()
        model.attention(true)
        // Coming on screen reads how full the disk is and nothing else.
        #expect(model.headline == Headline(title: "One scan finds what can go.", detail: "It goes through your files and apps, and changes nothing."))
        #expect(model.sweep.stage == .idle && model.atlas.map == nil && model.uninstaller.apps.isEmpty && context.work.isEmpty)
        #expect(model.scopes.map(\.title) == ["Clean", "Space", "Apps"] && !model.isSearchable && model.actions.map(\.label) == ["Scan"])
        model.scope = "space"
        #expect(model.headline == Headline(title: "200 GB free of 500 GB.", detail: "A look shows what takes the rest.") && model.actions.map(\.label) == ["Look at your home folder"])
        model.attention(false)
        context.revoke()
        #expect(context.isClear)
    }

    @Test func nothingIsLookedAtWhileMacOSKeepsTheDiskShut() async throws {
        let desk = try Desk(), (model, context) = model(desk)
        defer { desk.remove() }
        try desk.fill()
        desk.isOpen = false
        model.start()
        model.attention(true)
        // Every page says the same and offers one thing: the way to the switch.
        let shut = Headline(title: "macOS keeps most of the disk to itself.", detail: "One switch opens it: Full Disk Access.", isAlert: true, offer: .init("Open settings") {})
        for scope in ["clean", "space", "apps"] {
            model.scope = scope
            #expect(!model.ground.isWholeDiskOpen && model.headline == shut && model.actions.map(\.label) == ["Open the settings for Full Disk Access"])
            #expect(!model.isSearchable && !model.handle(.down(extending: false)) && !model.handle(.escape))
        }
        // Whoever asks for a look, the page, a link or the palette: nothing is read, so macOS has nothing to ask.
        model.sweep.start()
        model.atlas.look(at: desk.home)
        model.visit("apps/Applications/Maker.app")
        model.seek("mak")
        for command in model.commands(matching: "mak") { command.run() }
        try? await Task.sleep(for: .milliseconds(120))
        #expect(model.sweep.stage == .idle && !model.atlas.isLooking && model.atlas.map == nil && model.uninstaller.apps.isEmpty && context.work.isEmpty)
        #expect(model.commands(matching: "mak").map(\.title) == ["Scan this Mac for what can go", "See where the disk space went"])
        model.headline.offer?.run()
        try #require(model.actions.first).run()
        #expect(desk.settingsOpened == 2)

        // The switch is on: the next time the module comes on screen it is as if it had always been.
        desk.isOpen = true
        model.scope = "clean"
        model.attention(false)
        model.attention(true)
        #expect(model.ground.isWholeDiskOpen && model.headline.title == "One scan finds what can go.")
        // And off again, a scan that is asked for notices it without waiting for the next time on screen.
        desk.isOpen = false
        model.sweep.start()
        #expect(model.sweep.stage == .idle && model.headline == shut && context.work.isEmpty)
    }

    @Test func whichAppsAreOpenIsNoticedOnlyWhileSomebodyLooks() throws {
        let desk = try Desk(), (model, context) = model(desk)
        defer { desk.remove() }
        model.start()
        #expect(context.isClear && desk.onApps == nil)
        model.attention(true)
        #expect(context.notes == [noticesApps] && !model.ground.running.uses(.folder("com.maker.app")))
        desk.running = [("com.maker.app", "Maker")]
        #expect(model.ground.running.uses(.folder("com.maker.app")))
        // Coming back twice in a row does not watch twice.
        model.attention(true)
        #expect(context.notes == [noticesApps])
        model.attention(false)
        #expect(context.isClear && desk.onApps == nil)
        desk.running = []
        #expect(model.ground.running.uses(.folder("com.maker.app")), "nobody looks, nobody asks")
        model.attention(true)
        #expect(!model.ground.running.uses(.folder("com.maker.app")))
    }

    @Test func settingsOfAnEarlierVersionStillCount() throws {
        let desk = try Desk()
        defer { desk.remove() }
        let file = desk.root.appending(path: "settings/storage.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"skipsTrash": true, "countsClouds": true}"#.utf8).write(to: file)
        let settings = model(desk).0.ground.settings
        #expect(settings.countsClouds && settings.spared.isEmpty && settings.order == .name && settings.last == nil)
    }
}

@MainActor
@Suite(.serialized)
struct StorageCleanTests {
    @Test func oneScanFillsTheShelvesAndTicksWhatComesBackByItself() async throws {
        let desk = try Desk(), (model, context) = model(desk), sweep = model.sweep, gate = DispatchSemaphore(value: 0)
        defer { desk.remove() }
        try desk.fill()
        desk.scanGate.value = gate
        model.start()
        model.attention(true)
        try #require(model.actions.last).run()
        await settle { sweep.finds[.trash] != nil }
        // The first shelf is filled while the others are still looked for.
        #expect(sweep.stage == .scanning && sweep.finds.count == 1 && context.work == ["Looks for what can go"] && model.actions.map(\.label) == ["Stop"])
        #expect(model.headline == Headline(title: "Looking for what can go.", detail: "\(1_234.formatted()) files and folders so far, now in Library/Caches."))
        #expect(sweep.ticked.isEmpty && sweep.ticks(of: .trash) == .none)
        gate.signal()
        await settle { sweep.stage == .found }
        #expect(context.work.isEmpty && sweep.finds.count == 7 && sweep.finds[.files] == [])
        // Ticked is what comes back by itself. What may hold more than that is not, nor is anything of the user's.
        #expect(Set(sweep.ticked.map { ($0 as NSString).lastPathComponent }) == ["com.closed.app", "old.log", "App-abc"])
        #expect(sweep.ticks(of: .junk) == .some && sweep.ticks(of: .developer) == .all && sweep.ticks(of: .installers) == .none)
        #expect(sweep.selection().total == Int64(8_000 * 1024) && sweep.bytes(on: .junk) == Int64(7_500 * 1024), "what is in use is shown, not counted")
        #expect(model.headline.title == "8.2 MB can go right away." && model.actions.map(\.label) == ["Scan again", "Clean 8.2 MB"])

        // A second scan knows what was ticked by hand, and a kind whose ticks were taken off stays without.
        desk.scanGate.value = nil
        sweep.toggle(try #require(sweep.finds[.installers]?.first?.items.first), in: try #require(sweep.finds[.installers]?.first))
        sweep.toggle(try #require(sweep.finds[.developer]?.first))
        sweep.toggle(try #require(sweep.finds[.junk]?[1].items.first), in: try #require(sweep.finds[.junk]?[1]))
        sweep.start()
        #expect(sweep.finds.isEmpty)
        await settle { sweep.stage == .found }
        #expect(Set(sweep.ticked.map { ($0 as NSString).lastPathComponent }) == ["com.closed.app", "Maker.dmg"])
        // So does a later one, after the app was started anew: single things and whole kinds alike.
        let later = fresh(desk)
        later.attention(true)
        later.sweep.start()
        await settle { later.sweep.stage == .found }
        #expect(Set(later.sweep.ticked.map { ($0 as NSString).lastPathComponent }) == ["com.closed.app"] && later.ground.settings.spared.contains("xcode"))
        // Set again, they are ticked at the next one as well.
        later.sweep.toggle(.developer)
        #expect(later.sweep.ticks(of: .developer) == .all && !later.ground.settings.spared.contains("xcode"))
    }

    @Test func aShelfLosesItsTicksAndGetsThemBackTheWayTheyWere() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        let (model, _) = try await scanned(desk), sweep = model.sweep, before = sweep.ticked
        sweep.toggle(.junk)
        #expect(sweep.ticks(of: .junk) == .none && sweep.selection().total == Int64(3_000 * 1024))
        sweep.toggle(.junk)
        #expect(sweep.ticked == before, "what may hold more than a cache did not get a tick it never had")
        // Where all of it is one decision, the shelf is ticked as a whole; where it is many, it opens.
        sweep.toggle(.installers)
        #expect(sweep.ticks(of: .installers) == .all && sweep.shelf == nil)
        sweep.toggle(.duplicates)
        #expect(sweep.ticks(of: .duplicates) == .none && sweep.shelf == .duplicates && model.isSearchable && model.prompt == "Search duplicates")
        #expect(model.handle(.escape) && sweep.shelf == nil && !model.handle(.escape))
        sweep.open(.files)
        #expect(sweep.shelf == nil, "a shelf with nothing on it does not open")
        // What is only shown never gets a tick.
        let inUse = try #require(sweep.finds[.junk]?.last)
        sweep.toggle(inUse.items[0], in: inUse)
        #expect(inUse.kind == .inUse && !sweep.ticked.contains(inUse.items[0].id) && sweep.ticks(of: inUse) == .none)
    }

    @Test func whatComesBackIsGoneAtOnceAndWhatIsTheUsersGoesToTheTrash() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        let (model, context) = try await scanned(desk), sweep = model.sweep
        sweep.toggle(.installers)
        #expect(model.headline == Headline(title: "14 MB can go.", detail: "8.2 MB is freed at once and 6.1 MB goes to the Trash."))
        try #require(model.actions.last).run()
        #expect(sweep.stage == .cleaning && context.work == ["Takes away what was ticked"] && model.actions.map(\.label) == ["Stop"])
        await settle { sweep.stage == .done }
        #expect(desk.removed.value == ["forGood: com.closed.app", "forGood: old.log", "forGood: App-abc", "trash: Maker.dmg", "trash: Other.pkg"])
        #expect(model.headline == Headline(title: "8.2 MB freed.", detail: "6.1 MB more is in the Trash and can be put back.") && context.work.isEmpty)
        #expect(!desk.isThere("home/Library/Caches/com.closed.app") && desk.isThere("home/Library/Caches/io.tunes") && desk.isThere("home/Library/Caches/com.open.app"))
        #expect(desk.isThere("home/.Trash/Maker.dmg") && !desk.isThere("home/Downloads/Maker.dmg"))
        // The shelves show what is left, and what was thrown away lies on the one of the Trash.
        #expect(sweep.finds[.developer] == [] && sweep.finds[.installers] == [] && sweep.finds[.junk]?.map(\.id) == ["caches", "in-use"])
        #expect(sweep.finds[.trash]?.first?.items.map(\.title) == ["Maker.dmg", "old.mov", "older.zip", "Other.pkg"] || sweep.finds[.trash]?.first?.items.count == 4)
        #expect(model.ground.settings.last == .init(bytes: 8_000 * 1024, time: Desk.now) && sweep.ticked.isEmpty)

        // One press puts back what was the user's, to where it was and on its shelf.
        #expect(model.actions.map(\.label) == ["Scan again", "Put it back"])
        try #require(model.actions.last).run()
        await settle { model.ground.notice != nil }
        #expect(model.headline == Headline(title: "Everything is back where it was.", detail: "6.1 MB in all."))
        #expect(desk.isThere("home/Downloads/Maker.dmg") && desk.isThere("home/Desktop/Other.pkg") && !desk.isThere("home/.Trash/Maker.dmg"))
        #expect(sweep.finds[.installers]?.first?.items.map(\.title) == ["Maker.dmg", "Other.pkg"] && sweep.finds[.trash]?.first?.items.count == 2 && sweep.ticked.isEmpty)
        #expect(sweep.stage == .found && model.bin.thrown.isEmpty)
    }

    @Test func freeingTheRoomTakesExactlyWhatWasThrownAway() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        let (model, _) = try await scanned(desk), sweep = model.sweep
        sweep.toggle(.junk)
        sweep.toggle(.developer)
        sweep.toggle(.installers)
        sweep.clean()
        await settle { model.bin.outcome != nil }
        #expect(model.headline == Headline(title: "6.1 MB is in the Trash.", detail: "Put it back, or free the room.") && model.ground.settings.last == nil)
        // The button comes to stand where the one that cleans was: a double click frees nothing.
        model.bin.freeRoom()
        #expect(!model.bin.canFree && model.bin.work == nil && desk.isThere("home/.Trash/Maker.dmg"))
        await settle { model.bin.canFree }
        model.bin.freeRoom()
        await settle { model.bin.outcome != nil }
        #expect(model.headline == Headline(title: "6.1 MB freed.", detail: "200 GB is free now.") && model.bin.thrown.isEmpty)
        // What lay in the Trash before is none of its business.
        #expect(!desk.isThere("home/.Trash/Maker.dmg") && !desk.isThere("home/.Trash/Other.pkg") && desk.isThere("home/.Trash/old.mov") && desk.isThere("home/.Trash/older.zip"))
        #expect(sweep.finds[.trash]?.first?.items.count == 2 && model.actions.map(\.label) == ["Scan again"])
    }

    @Test func onlyTheTrashIsAskedForTwice() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        let (model, _) = try await scanned(desk), sweep = model.sweep
        sweep.toggle(.trash)
        #expect(sweep.ticks(of: .trash) == .all && model.headline.detail == "8.2 MB is freed at once and 3.1 MB leaves the Trash for good.")
        sweep.clean()
        #expect(sweep.isArmed && sweep.stage == .found && desk.removed.value.isEmpty)
        #expect(model.headline == Headline(title: "Empty 3.1 MB from the Trash?", detail: "Nothing brings it back. Press again.", isAlert: true) && model.actions.last?.label == "Press again to clean")
        // A change of mind takes the question back, and so does going somewhere else.
        sweep.toggle(.developer)
        #expect(!sweep.isArmed)
        sweep.clean()
        model.attention(false)
        model.attention(true)
        #expect(!sweep.isArmed && desk.removed.value.isEmpty)
        // Cleaning one shelf alone asks for nothing that lies on another.
        sweep.open(.junk)
        sweep.clean(.junk)
        await settle { sweep.stage == .done }
        #expect(desk.removed.value == ["forGood: com.closed.app", "forGood: old.log"] && desk.isThere("home/.Trash/old.mov"))
        sweep.toggle(.developer)
        #expect(sweep.stage == .found, "a new tick ends what the last cleaning had to say")
        sweep.close()
        sweep.clean()
        sweep.clean()
        await settle { sweep.stage == .done }
        #expect(!desk.isThere("home/.Trash/old.mov") && sweep.finds[.trash] == [] && !desk.isThere("home/Library/Developer/Xcode/DerivedData/App-abc"))
    }

    @Test func oneCopyAlwaysStays() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        let (model, _) = try await scanned(desk), sweep = model.sweep
        sweep.toggle(.junk)
        sweep.toggle(.developer)
        sweep.open(.duplicates)
        var pile = try #require(sweep.finds[.duplicates]?.first)
        // All ticked at once: the first of each stays. Two of three lakes and one of two plans can go.
        sweep.toggle(pile)
        #expect(sweep.ticked == Set([1, 2, 4].map { pile.items[$0].id }) && sweep.ticks(of: pile) == .all && sweep.selection().total == Int64(7_000 * 1024) && pile.bytes == Int64(7_000 * 1024))
        // The one that stays is ticked as well: another one loses its tick, never the last one.
        sweep.toggle(pile.items[0], in: pile)
        #expect(sweep.ticked == Set([0, 2, 4].map { pile.items[$0].id }))
        // The other plan is gone by the time it is cleaned: this one is the last, and stays.
        try FileManager.default.removeItem(at: pile.items[3].url)
        sweep.clean(.duplicates)
        await settle { sweep.stage == .done }
        #expect(desk.removed.value == ["trash: lake.mov", "trash: lake.mov"] && desk.isThere("home/Downloads/lake.mov") && desk.isThere("home/Downloads/plan.pdf"))
        #expect(!desk.isThere("home/Movies/lake.mov") && !desk.isThere("home/Desktop/lake.mov"))
        #expect(model.headline == Headline(title: "6.1 MB is in the Trash.", detail: "plan.pdf stayed: it is the last copy."))
        // The last of three copies is no copy any more, until the others come back.
        #expect(sweep.finds[.duplicates]?.first?.copies.map(\.count) == [2])
        model.bin.putBack()
        await settle { model.ground.notice != nil }
        pile = try #require(sweep.finds[.duplicates]?.first)
        #expect(Set(pile.copies.map(\.count)) == [2, 3] && desk.isThere("home/Movies/lake.mov"))
    }

    @Test func whatIsInUseByNowStaysAndSoDoesTheDataOfAnAppThatDoes() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        let (model, _) = try await scanned(desk), sweep = model.sweep, unused = try #require(sweep.finds[.apps]?.first)
        // Both were opened in the moment before the press, and macOS told nobody yet: neither the
        // app nor the cache of the other one is touched.
        desk.onApps = nil
        desk.running = [("com.maker.app", "Maker"), ("com.closed.app", "Closed")]
        sweep.toggle(.developer)
        sweep.toggle(unused.items[0], in: unused)
        sweep.clean()
        await settle { sweep.stage == .done }
        #expect(desk.removed.value == ["forGood: old.log"] && desk.unloaded.value.isEmpty)
        #expect(model.headline == Headline(title: "1 MB freed.", detail: "2 things stayed: their apps are open.") && sweep.finds[.apps]?.first?.items.count == 1)

        // The app belongs to somebody else: what it needs stays with it, and the Finder is offered.
        desk.running = []
        desk.held.value = ["Maker.app"]
        sweep.toggle(.junk)
        sweep.clean()
        await settle { sweep.stage == .done }
        #expect(desk.removed.value.count == 1 && desk.unloaded.value.isEmpty && desk.isThere("home/Library/Application Support/Maker/data.db"))
        #expect(model.headline == Headline(title: "Maker stayed.", detail: "It is not yours to remove. The Finder asks for a password.", isAlert: true, offer: .init("Show") {}))
        model.headline.offer?.run()
        #expect(desk.revealed == ["Maker.app"])

        // Now it goes, with all it left. What stays of that is counted as staying.
        desk.held.value = ["Maker"]
        sweep.clean()
        await settle { sweep.stage == .done }
        #expect(desk.removed.value.suffix(2) == ["trash: Maker.app", "trash: com.maker.app.agent.plist"] && desk.unloaded.value == ["com.maker.app.agent"])
        #expect(model.bin.outcome?.trashed == Int64(3_000 * 1024) && model.bin.outcome?.stayed.map(\.why) == [.held] && sweep.finds[.apps] == [])
    }

    @Test func theCachesOfAnAppGoWithItWhenItOpensAndComeBackWhenItQuits() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        let maker = try desk.app("Maker", "com.maker.app"), other = try desk.app("Other", "org.other.tool")
        desk.running = [("com.maker.app", "Maker")]
        desk.finds.value = try [(.junk, [
            desk.pile(.caches, [desk.junk("Library/Caches/org.other.tool", 900, owner: .app(other)), desk.junk("Library/Caches/com.closed.app", 400, owner: .folder("com.closed.app"))]),
            desk.pile(.inUse, [desk.junk("Library/Caches/com.maker.app", 600, owner: .app(maker))]),
        ])]
        let (model, _) = model(desk), sweep = model.sweep
        model.attention(true)
        sweep.start()
        await settle { sweep.stage == .found }
        func names(_ kind: Kind) -> [String]? { sweep.finds[.junk]?.first { $0.kind == kind }?.items.map(\.title) }
        #expect(names(.inUse) == ["com.maker.app"] && sweep.selection().total == 1_300 * 1024)

        // Its row offers to quit it. Once it is gone, its caches are among those that can go, in their place and ticked.
        sweep.quit(maker)
        #expect(desk.quit == ["com.maker.app"] && model.headline == Headline(title: "Maker was asked to quit.", detail: "Once it is closed, its caches can go."))
        #expect(names(.inUse) == ["com.maker.app"], "it may have something to save first")
        desk.running = []
        #expect(names(.caches) == ["org.other.tool", "com.maker.app", "com.closed.app"] && names(.inUse) == nil && sweep.selection().total == 1_900 * 1024)

        // An app that opens takes its own along, and the shelf gets the line for it back.
        desk.running = [("org.other.tool.helper", "Other Helper"), ("com.closed.app", "Closed")]
        #expect(names(.caches) == ["com.maker.app"] && names(.inUse) == ["org.other.tool", "com.closed.app"] && sweep.ticked.count == 1)
        // What the user took the tick off stays without one, however often its app comes and goes.
        desk.running = []
        let caches = try #require(sweep.finds[.junk]?.first)
        sweep.toggle(caches.items[0], in: caches)
        desk.running = [("org.other.tool", "Other")]
        desk.running = []
        #expect(names(.caches) == ["org.other.tool", "com.maker.app", "com.closed.app"] && !sweep.ticked.contains { $0.hasSuffix("org.other.tool") } && sweep.ticked.count == 2)
        // With all of them open there is nothing left to clean, and the shelf still says why.
        desk.running = [("org.other.tool", "Other"), ("com.maker.app", "Maker"), ("com.closed.app", "Closed")]
        #expect(names(.caches) == nil && sweep.bytes() == 0 && sweep.finds[.junk]?.count == 1 && model.headline.title == "Nothing worth cleaning.")
        #expect(model.actions.map(\.label) == ["Scan again"] && model.actions[0].role == .primary)
    }

    @Test func aShelfSaysInOneLineWhatLiesOnIt() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        let (model, _) = try await scanned(desk), sweep = model.sweep
        // Kinds where most comes back by itself, the largest first and what is only shown last; things where one decides.
        #expect(sweep.summary(of: .junk) == ["Caches, old logs, open apps' caches", "Caches, old logs and 1 more", "Caches and 2 more"] && sweep.summary(of: .developer) == ["Xcode builds"])
        #expect(sweep.summary(of: .apps) == ["Maker"] && sweep.summary(of: .installers).first == "Maker.dmg, Other.pkg" && sweep.summary(of: .duplicates).first == "lake.mov, plan.pdf" && sweep.summary(of: .files).isEmpty)
        let trash = try #require(sweep.finds[.trash]?.first), apps = try #require(sweep.finds[.apps]?.first), caches = try #require(sweep.finds[.junk]?.first)
        #expect(sweep.detail(of: trash.items[0], in: trash) == "Thrown away 9 days ago" && sweep.age(of: trash.items[0], in: trash) == nil)
        #expect(sweep.detail(of: apps.items[0], in: apps) == "2 leftovers go with it" && sweep.age(of: apps.items[0], in: apps) == "9 months ago")
        #expect(sweep.detail(of: caches.items[0], in: caches) == "Library/Caches" && sweep.detail(of: caches.items[1], in: caches) == "May hold music for offline use" && sweep.age(of: caches.items[0], in: caches) == nil)
        // A date nobody opened it on says so, and a name of its own begins the way it is written.
        let film = try desk.junk("Movies/film.mov", 100, last: .added(Desk.now - 3 * Desk.day)), software = try desk.junk("Library/iTunes/iPhone.ipsw", 9_000)
        #expect(sweep.age(of: film, in: desk.pile(.old, [film])) == "added 3 days ago")
        desk.finds.value = [(.junk, [desk.pile(.updates, [software]), desk.pile(.logs, [film])])]
        sweep.start()
        await settle { sweep.stage == .found }
        #expect(sweep.summary(of: .junk) == ["iPhone software, old logs", "iPhone software and 1 more"])
    }

    @Test func aScanAndACleaningCanBeStopped() async throws {
        let desk = try Desk(), (model, context) = model(desk), sweep = model.sweep, gate = DispatchSemaphore(value: 0)
        defer { desk.remove() }
        try desk.fill()
        desk.scanGate.value = gate
        model.start()
        model.attention(true)
        sweep.start()
        await settle { sweep.finds[.trash] != nil }
        try #require(model.actions.last).run()
        // What was found until then is right, and stays. What comes in late does not.
        #expect(sweep.stage == .found && context.work.isEmpty && sweep.finds.count == 1)
        gate.signal()
        try? await Task.sleep(for: .milliseconds(80))
        #expect(sweep.finds.count == 1)

        desk.scanGate.value = nil
        sweep.start()
        await settle { sweep.stage == .found }
        desk.removeGate.value = gate
        sweep.clean()
        #expect(sweep.stage == .cleaning && model.headline == Headline(title: "Cleaning.", detail: "com.closed.app, 1 of 3"))
        // Nothing else can be ticked or taken away meanwhile. The thing at hand is finished, the rest stays.
        sweep.toggle(.installers)
        #expect(sweep.ticks(of: .installers) == .none)
        try #require(model.actions.last).run()
        gate.signal()
        await settle { sweep.stage == .done }
        #expect(desk.removed.value == ["forGood: com.closed.app"] && model.headline.title == "4.1 MB freed." && desk.isThere("home/Library/Logs/old.log"))
    }

    @Test func whoeverWentElsewhereIsToldThere() async throws {
        let desk = try Desk(), (model, context) = model(desk), gate = DispatchSemaphore(value: 0)
        defer { desk.remove() }
        try desk.fill()
        var said: [Headline] = [], ways: [String] = [], revealed = 0
        context.host.onAnnounce = { said.append($0) }
        context.host.onReveal = { revealed += 1 }
        context.host.onWay = { module, place in { ways.append("\(module.rawValue)/\(place)") } }
        desk.scanGate.value = gate
        model.start()
        model.attention(true)
        model.sweep.start()
        model.attention(false)
        gate.signal()
        await settle { !said.isEmpty }
        #expect(said.map(\.title) == ["8.2 MB can go right away."] && said[0].offer?.title == "Show")
        said[0].offer?.run()
        #expect(ways == ["storage/clean"] && revealed == 1)
        model.sweep.clean()
        await settle { said.count == 2 }
        #expect(said.last == Headline(title: "8.2 MB freed.", detail: "200 GB is free now."))
        // The next time the page is opened it knows about the last cleaning.
        let later = fresh(desk)
        later.attention(true)
        #expect(later.headline.detail == "The last cleaning freed 8.2 MB, today.")
    }

    @Test func aRealScanAndCleaningFromEndToEnd() async throws {
        let desk = try Desk(), (model, _) = model(desk), sweep = model.sweep
        defer { desk.remove() }
        try desk.file("home/Library/Caches/com.closed.app/data", kilobytes: 2_500)
        try desk.file("home/Library/Caches/com.open.app/data", kilobytes: 1_500)
        try desk.file("home/Library/Developer/Xcode/DerivedData/App-abc/Build/app.o", kilobytes: 3_000)
        try desk.file("home/Documents/thesis.pdf", kilobytes: 900)
        try desk.file("home/Downloads/tool.dmg", kilobytes: 2_000)
        desk.running = [("com.open.app", "Open")]
        model.start()
        model.attention(true)
        sweep.start()
        await settle { sweep.stage == .found }
        #expect(sweep.finds.count == Shelf.allCases.count && sweep.finds[.installers]?.first?.items.map(\.title) == ["tool.dmg"])
        #expect(Set(sweep.ticked.map { ($0 as NSString).lastPathComponent }) == ["com.closed.app", "App-abc"])
        // The same look drew the map of the home folder.
        #expect(model.atlas.map?.location.path == desk.home.path && model.atlas.shown?.children.map(\.name).contains("Library") == true)
        let before = try #require(model.atlas.shown?.bytes)
        sweep.clean()
        await settle { sweep.stage == .done }
        #expect(model.headline.title == "5.6 MB freed." && !desk.isThere("home/Library/Caches/com.closed.app") && !desk.isThere("home/Library/Developer/Xcode/DerivedData/App-abc"))
        #expect(desk.isThere("home/Library/Caches/com.open.app/data") && desk.isThere("home/Documents/thesis.pdf") && desk.isThere("home/Downloads/tool.dmg"))
        #expect(model.atlas.shown?.bytes == before - Int64(5_500 * 1024), "the map knows what left it")
    }
}

@MainActor
@Suite(.serialized)
struct StorageSpaceTests {
    @Test func cloudFoldersStayOutOfALookUntilTheyAreAskedFor() async throws {
        let desk = try Desk(), (model, _) = model(desk), atlas = model.atlas
        defer { desk.remove() }
        try desk.file("home/Movies/holiday.mov", kilobytes: 2_000)
        try desk.file("home/Library/CloudStorage/Drive/kept-here.bin", kilobytes: 3_000)
        model.start()
        model.attention(true)
        atlas.look(at: desk.home)
        await settle { atlas.map != nil }
        let without = try #require(atlas.map)
        #expect(without.clouds == ["Library/CloudStorage"] && without.root.bytes < 2_100 * 1024 && !model.ground.settings.countsClouds)
        #expect(atlas.shown?.children.first { $0.name == "Library" }?.children.map(\.isCloud) == [true])

        // Asked for, they count with what they keep on this Mac: the picture is taken anew and the choice remembered.
        model.setCountsClouds(true)
        #expect(atlas.isLooking)
        await settle { !atlas.isLooking && atlas.map?.clouds.isEmpty == true }
        #expect((atlas.map?.root.bytes ?? 0) >= 5_000 * 1024 && fresh(desk).ground.settings.countsClouds)
        // Before the first look there is no picture to take anew.
        let second = fresh(desk)
        second.setCountsClouds(false)
        #expect(!second.atlas.isLooking && !second.ground.settings.countsClouds)
    }

    @Test func aLookShowsWhereTheRoomWentAndLeadsIntoIt() async throws {
        let desk = try Desk(), (model, context) = model(desk), atlas = model.atlas
        defer { desk.remove() }
        try desk.file("home/Movies/holiday.mov", kilobytes: 20_000)
        try desk.file("home/Projects/app/build/big.o", kilobytes: 3_000)
        try desk.file("home/Projects/site/bundle.js", kilobytes: 1_500)
        try desk.file("home/notes.txt", kilobytes: 12)
        model.start()
        model.attention(true)
        model.scope = "space"
        try #require(model.actions.first).run()
        #expect(atlas.isLooking && context.work == ["Looks at where the room on the disk went"] && model.headline.title == "Looking where the room went." && model.actions.map(\.label) == ["Stop looking"])
        await settle { atlas.map != nil }
        #expect(!atlas.isLooking && context.work.isEmpty && atlas.shown?.children.map(\.name) == ["Movies", "Projects"])
        #expect(model.headline.title == "Your home takes 25 MB." && atlas.location()?.path == desk.home.path && model.actions.map(\.label) == ["Look again"])

        // The arrow keys walk the list; Return goes into what is picked, ⌘Return shows it in the Finder.
        #expect(model.handle(.down(extending: false)) && atlas.pickedNode?.name == "Movies" && model.handle(.down(extending: false)) && model.handle(.down(extending: false)))
        #expect(atlas.pickedNode?.name == "Projects" && model.actions.map(\.label) == ["Look again", "Show Projects in the Finder", "Open Projects"])
        try #require(model.actions.last).run()
        #expect(atlas.trail.map(\.name) == ["home", "Projects"] && atlas.picked == nil, "a new folder starts without a pick")
        #expect(model.handle(.up(extending: false)) && atlas.pickedNode?.name == "site" && model.handle(.escape) && atlas.picked == nil && model.handle(.escape) && atlas.trail.count == 1)

        // Into a folder, and back up with Esc, one folder at a time.
        let projects = try #require(atlas.shown?.children.last)
        atlas.enter(projects)
        #expect(model.headline == Headline(title: "Projects takes 4.6 MB.", detail: "18 % of your home."))
        let app = try #require(atlas.shown?.children.first)
        atlas.enter(app)
        #expect(atlas.location(of: app.children[0])?.path == desk.home.appending(path: "Projects/app/build").path)
        atlas.reveal(app.children[0])
        #expect(desk.revealed == ["build"])
        // Something that is not in the folder shown cannot be entered. A line without anything in it is picked.
        atlas.enter(projects)
        #expect(atlas.trail.count == 3 && model.handle(.escape) && model.handle(.escape) && atlas.trail.count == 1 && !model.handle(.escape))

        // A look that is stopped shows nothing new.
        atlas.look(at: desk.root)
        atlas.stop()
        try? await Task.sleep(for: .milliseconds(120))
        #expect(!atlas.isLooking && atlas.trail.first?.name == "home" && context.work.isEmpty)
    }

    @Test func whatIsThrownAwayLeavesTheMapAndComesBackToItsPlace() async throws {
        let desk = try Desk(), (model, _) = model(desk), atlas = model.atlas
        defer { desk.remove() }
        try desk.file("home/Movies/holiday.mov", kilobytes: 20_000)
        try desk.file("home/Projects/site/bundle.js", kilobytes: 1_500)
        try desk.file("home/Projects/app/big.o", kilobytes: 3_000)
        try desk.app("Maker", "com.maker.app", megabytes: 3)
        model.start()
        model.attention(true)
        model.scope = "space"
        atlas.look(at: desk.home)
        await settle { atlas.map != nil }
        // A folder every home has is not offered, what lies in it is.
        #expect(atlas.shown?.children.map { atlas.canTrash($0) } == [false, true])
        let projects = try #require(atlas.shown?.children.last)
        atlas.enter(projects)
        atlas.trash(try #require(atlas.shown?.children.last))
        await settle { model.bin.outcome != nil }
        #expect(!desk.isThere("home/Projects/site") && desk.isThere("home/.Trash/site/bundle.js"))
        #expect(atlas.shown?.children.map(\.name) == ["app"] && atlas.shown?.bytes == Int64(3_000 * 1024) && atlas.trail[0].bytes == Int64(24_500 * 1024), "it still takes its room, in the Trash")
        #expect(atlas.trail[0].children.map(\.name) == ["Movies", "Projects", ".Trash"] && model.headline == Headline(title: "site is in the Trash.", detail: "1.5 MB. Put it back, or free the room."))
        #expect(model.actions.map(\.label) == ["Look again", "Put it back"])
        try #require(model.actions.last).run()
        await settle { model.ground.notice != nil }
        #expect(desk.isThere("home/Projects/site/bundle.js") && atlas.shown?.children.map(\.name) == ["app", "site"] && model.headline == Headline(title: "site is back.", detail: "1.5 MB in all."))
        // What macOS holds stays, in the map as on the disk.
        desk.held.value = ["app"]
        atlas.trash(try #require(atlas.shown?.children.first))
        await settle { model.bin.outcome != nil }
        #expect(atlas.shown?.children.map(\.name) == ["app", "site"] && model.headline == Headline(title: "Nothing was taken away.", detail: "app stayed: macOS holds it.", isAlert: true))
        // The folder that is shown goes from elsewhere: whoever stood in it stands in the one above.
        desk.held.value = []
        model.bin.take([Bin.Errand(junk: Junk(url: desk.home.appending(path: "Projects"), bytes: projects.bytes), fate: .remade, roots: [desk.home])])
        await settle { model.bin.outcome?.freed ?? 0 > 0 }
        #expect(atlas.trail.map(\.name) == ["home"] && atlas.trail[0].bytes == Int64(20_000 * 1024))

        // Seen from the top of the disk, an app is known as one: it goes with what it left behind.
        atlas.look(at: desk.root.appending(path: "Applications"))
        await settle { atlas.map?.location.lastPathComponent == "Applications" }
        let app = try #require(atlas.shown?.children.first)
        #expect(app.name == "Maker.app" && atlas.app(app)?.path == desk.root.appending(path: "Applications/Maker.app").path && atlas.canTrash(app))
    }
}

@MainActor
@Suite(.serialized)
struct StorageAppsTests {
    /// Two apps, and what they left in the Library.
    private func furnish(_ desk: Desk) throws {
        try desk.app("Maker", "com.maker.app", megabytes: 3)
        try desk.app("Other", "org.other.tool", megabytes: 1)
        for path in ["Application Support/Maker/data.db", "Caches/com.maker.app/blob", "Preferences/com.maker.app.plist", "Preferences/org.other.tool.plist"] {
            try desk.file("home/Library/\(path)", kilobytes: 500)
        }
        try desk.file("System/LaunchDaemons/com.maker.app.helper.plist")
    }

    @Test func theAppsAreReadWhenTheirPageIsOpenedOrSomebodyTypes() async throws {
        let desk = try Desk(), (model, context) = model(desk), uninstaller = model.uninstaller
        defer { desk.remove() }
        try furnish(desk)
        model.start()
        model.attention(true)
        #expect(uninstaller.apps.isEmpty && context.work.isEmpty)
        // The palette needs their names only: their sizes wait for the page.
        model.seek("")
        #expect(model.commands(matching: "mak").count == 2)
        model.seek("mak")
        await settle { uninstaller.apps.count == 2 && context.work.isEmpty }
        #expect(model.commands(matching: "mak").suffix(2).map(\.title) == ["Uninstall Maker", "Uninstall Other"] && uninstaller.sizes.isEmpty)
        model.scope = "apps"
        await settle { uninstaller.sizes.count == 2 && context.work.isEmpty }
        #expect(uninstaller.listed.map(\.name) == ["Maker", "Other"] && model.isSearchable && model.prompt == "Search apps" && context.work.isEmpty)
        #expect(model.headline == Headline(title: "2 apps can go.", detail: "Each with what it left in the Library.") && model.actions.isEmpty)
        model.query = "oth"
        #expect(uninstaller.listed.map(\.name) == ["Other"])
        model.query = ""
        uninstaller.sort(by: .size)
        #expect(uninstaller.listed.map(\.name) == ["Maker", "Other"] && fresh(desk).ground.settings.order == .size)
    }

    @Test func thoseNobodyOpenedForLongestComeFirst() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        try furnish(desk)
        try desk.app("Zebra", "com.zebra.app", megabytes: 1)
        var world = desk.world
        world.lastOpened = { url in ["Maker.app": Desk.now - 5 * Desk.day, "Zebra.app": Desk.now - 400 * Desk.day][url.lastPathComponent] }
        let context = ModuleContext(host: ModuleHost(root: .off), directory: desk.root.appending(path: "settings"), pulse: Pulse(), name: "Storage"), model = StorageModel(context: context, world: world)
        model.attention(true)
        model.uninstaller.sort(by: .used)
        model.scope = "apps"
        await settle { model.uninstaller.apps.count == 3 }
        #expect(model.uninstaller.listed.map(\.name) == ["Zebra", "Maker", "Other"], "of an app Spotlight knows nothing about, nobody can say that it rests")
    }

    @Test func anAppGoesWithWhatItLeftBehindAndComesBackWithIt() async throws {
        let desk = try Desk(), (model, _) = model(desk), uninstaller = model.uninstaller
        defer { desk.remove() }
        try furnish(desk)
        model.start()
        model.attention(true)
        model.scope = "apps"
        await settle { uninstaller.sizes.count == 2 }
        // The arrow keys pick an app, and what it left behind is looked for.
        #expect(model.handle(.down(extending: false)) && uninstaller.chosenApp?.name == "Maker")
        await settle { !uninstaller.isLookingForLeftovers }
        #expect(uninstaller.leftovers.map(\.url.lastPathComponent).suffix(1) == ["com.maker.app.helper.plist"] && uninstaller.leftovers.count == 4 && uninstaller.going.count == 3)
        #expect(model.headline == Headline(title: "Maker: 4.7 MB", detail: "With 3 leftovers in the Library."))
        // One of them is kept; the one in the Library of the whole Mac is never ours to remove.
        uninstaller.toggle(try #require(uninstaller.leftovers.first { $0.place == "Preferences" }))
        uninstaller.toggle(try #require(uninstaller.leftovers.last))
        #expect(Set(uninstaller.going.map(\.place)) == ["Application Support", "Caches"] && model.headline.detail == "With 2 leftovers in the Library.")

        // An open app is not removed from under itself.
        desk.running = [("com.maker.app", "Maker")]
        try #require(model.actions.first).run()
        #expect(model.headline == Headline(title: "Maker is open.", detail: "Quit it first: an open app writes its files right back.", isAlert: true, offer: .init("Quit it") {}) && desk.removed.value.isEmpty)
        model.headline.offer?.run()
        let maker = try #require(uninstaller.chosenApp)
        #expect(desk.quit == ["com.maker.app"] && uninstaller.isRunning(maker))
        desk.running = []
        #expect(!uninstaller.isRunning(maker), "the page notices by itself that it was closed")

        // One press moves the app and what goes with it to the Trash, and nothing else.
        uninstaller.uninstall()
        await settle { model.bin.outcome != nil }
        #expect(model.headline == Headline(title: "Maker is in the Trash.", detail: "4.2 MB. Put it back, or free the room.") && uninstaller.apps.map(\.name) == ["Other"] && uninstaller.chosen == nil)
        #expect(!desk.isThere("Applications/Maker.app") && !desk.isThere("home/Library/Caches/com.maker.app") && !desk.isThere("home/Library/Application Support/Maker"))
        #expect(desk.isThere("home/Library/Preferences/com.maker.app.plist") && desk.isThere("home/Library/Preferences/org.other.tool.plist") && desk.isThere("System/LaunchDaemons/com.maker.app.helper.plist"))
        #expect(model.actions.map(\.label) == ["Put it back"])
        try #require(model.actions.first).run()
        await settle { model.ground.notice != nil }
        #expect(model.headline == Headline(title: "Maker is back.", detail: "4.2 MB in all.") && uninstaller.apps.map(\.name) == ["Maker", "Other"])
        #expect(desk.isThere("Applications/Maker.app/Contents/MacOS/Maker") && desk.isThere("home/Library/Caches/com.maker.app/blob") && desk.isThere("home/Library/Application Support/Maker/data.db"))

        // An app the user cannot remove stays, with all that belongs to it.
        uninstaller.choose(uninstaller.apps.last)
        await settle { !uninstaller.isLookingForLeftovers }
        desk.held.value = ["Other.app"]
        uninstaller.uninstall()
        await settle { model.bin.outcome != nil }
        #expect(model.headline.title == "Other stayed." && desk.isThere("home/Library/Preferences/org.other.tool.plist") && uninstaller.apps.count == 2)
        #expect(model.handle(.escape) && uninstaller.chosen == nil && !model.handle(.escape))
    }

    @Test func anAppOfTheWholeMacGoesInTheFinderAndWhatItLeftGoesHere() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        try furnish(desk)
        var world = desk.world, said: [Headline] = []
        world.isOurs = { $0.lastPathComponent != "Maker.app" }
        let context = ModuleContext(host: ModuleHost(root: .off), directory: desk.root.appending(path: "settings"), pulse: Pulse(), name: "Storage"), model = StorageModel(context: context, world: world)
        let uninstaller = model.uninstaller
        context.host.onAnnounce = { said.append($0) }
        model.attention(true)
        model.scope = "apps"
        await settle { uninstaller.sizes.count == 2 }
        uninstaller.choose(uninstaller.apps.last)
        await settle { !uninstaller.isLookingForLeftovers }
        #expect(!uninstaller.isForeign && model.actions.map(\.label) == ["Uninstall Other"])
        uninstaller.choose(uninstaller.apps.first)
        await settle { !uninstaller.isLookingForLeftovers }
        #expect(uninstaller.isForeign && model.actions.map(\.label) == ["Show Maker in the Finder"])
        // The settings are to stay. The press shows the app in the Finder, and says what to do there once the panel is closed.
        uninstaller.toggle(try #require(uninstaller.leftovers.first { $0.place == "Preferences" }))
        try #require(model.actions.first).run()
        #expect(desk.revealed == ["Maker.app"] && desk.removed.value.isEmpty && said.isEmpty && model.bin.work == nil)
        model.attention(false)
        await settle { !said.isEmpty }
        #expect(said == [Headline(title: "Press ⌘⌫ in the Finder.", detail: "It asks for your password. What Maker left can go here after that.")])

        // Whoever comes back without having done it finds everything as it was.
        model.attention(true)
        #expect(uninstaller.chosenApp?.name == "Maker" && uninstaller.farewell == nil)
        model.attention(false)
        try FileManager.default.removeItem(at: desk.root.appending(path: "Applications/Maker.app"))
        model.attention(true)
        await settle { uninstaller.farewell != nil }
        #expect(uninstaller.apps.map(\.name) == ["Other"] && uninstaller.chosen == nil)
        #expect(model.headline == Headline(title: "Maker is gone.", detail: "1 MB it left in the Library are still here.", offer: .init("Clean up") {}))
        #expect(model.actions.map(\.label) == ["Clean up what Maker left"])
        model.headline.offer?.run()
        await settle { model.bin.outcome != nil }
        #expect(model.headline == Headline(title: "What Maker left is in the Trash.", detail: "1 MB. Put it back, or free the room.") && uninstaller.farewell == nil)
        #expect(Set(desk.removed.value) == ["trash: Maker", "trash: com.maker.app"] && desk.isThere("home/Library/Preferences/com.maker.app.plist"))
        #expect(model.actions.map(\.label) == ["Put it back"])
        try #require(model.actions.first).run()
        await settle { model.ground.notice != nil }
        #expect(model.headline.title == "What Maker left is back." && desk.isThere("home/Library/Caches/com.maker.app/blob") && uninstaller.apps.map(\.name) == ["Other"])
    }

    @Test func theListIsReadAnewOnceAnAppCameOrWasUpdated() async throws {
        let desk = try Desk(), (model, context) = model(desk), uninstaller = model.uninstaller
        defer { desk.remove() }
        try furnish(desk)
        model.attention(true)
        model.scope = "apps"
        await settle { uninstaller.sizes.count == 2 && context.work.isEmpty }
        let before = uninstaller.sizes
        // Nothing came or went: nothing is read again.
        model.attention(false)
        model.attention(true)
        #expect(context.work.isEmpty)
        try desk.app("Zebra", "com.zebra.app", megabytes: 1)
        model.attention(true)
        #expect(context.work == ["Lists the apps and their sizes"])
        // A way to an app that was just installed waits for the list.
        model.visit("apps" + desk.root.appending(path: "Applications/Zebra.app").path)
        await settle { uninstaller.sizes.count == 3 && context.work.isEmpty }
        #expect(uninstaller.apps.map(\.name) == ["Maker", "Other", "Zebra"] && uninstaller.chosenApp?.name == "Zebra")
        #expect(before.allSatisfy { uninstaller.sizes[$0.key] == $0.value })
    }

    @Test func aLinkLeadsToAPageAShelfOrAnApp() async throws {
        let desk = try Desk()
        defer { desk.remove() }
        let (model, _) = try await scanned(desk), path = desk.root.appending(path: "Applications/Maker.app").path
        model.visit("installers")
        #expect(model.area == .clean && model.sweep.shelf == .installers)
        model.visit("clean")
        #expect(model.sweep.shelf == nil)
        // "apps" is the page, not the shelf of that name.
        model.visit("apps" + path)
        #expect(model.area == .apps)
        await settle { model.uninstaller.chosen != nil }
        #expect(model.uninstaller.chosenApp?.name == "Maker")
        // The way there from elsewhere may name an app that is not Storage's to remove.
        model.visit("apps/System/Applications/Notes.app")
        #expect(model.headline == Headline(title: "Notes is not Storage's to remove.", detail: "It is part of macOS.", isAlert: true) && model.uninstaller.chosenApp?.name == "Maker")
        model.visit("apps/opt/Tool.app")
        #expect(model.headline == Headline(title: "Tool is not Storage's to remove.", detail: "Only what somebody put into Applications can go from here.", isAlert: true))
        model.visit("nowhere")
        model.visit("")
        #expect(model.area == .apps)

        // The palette knows what the scan found, and leads to it.
        #expect(model.commands(matching: "").map(\.title) == ["Scan this Mac for what can go", "See where the disk space went"])
        #expect(model.commands(matching: "dup").map(\.title) == ["Scan this Mac for what can go", "See where the disk space went", "Show system junk", "Show developer junk", "Show apps", "Show installers",
                                                                "Show duplicates", "Show trash", "Uninstall Maker"])
        try #require(model.commands(matching: "dup").first { $0.title == "Show duplicates" }).run()
        #expect(model.area == .clean && model.sweep.shelf == .duplicates)
        try #require(model.commands(matching: "mak").last).run()
        #expect(model.area == .apps && model.uninstaller.chosenApp?.name == "Maker")
    }
}
