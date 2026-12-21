import ForcequitterKit
import Foundation
import Testing
@testable import ModuleKit
@testable import Storage
@testable import StorageCore

/// A home folder that exists only for one test, and a record of what was asked of the world.
@MainActor
private final class Desk {
    let root = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    var running: [(identifier: String, name: String)] = []
    /// Full Disk Access is on.
    var isOpen = true
    var revealed: [String] = []
    var quit: [String] = []
    var opened = 0
    /// What the remover was asked for, by the last part of the path, and which way.
    let removed = Record()
    /// Paths that stay whatever is asked: as if macOS held them.
    let held = Record()
    /// Jobs that were taken out of launchd.
    let unloaded = Record()

    final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        var all: [String] { lock.withLock { values } }
        func add(_ value: String) { lock.withLock { values.append(value) } }
    }

    var home: URL { root.appending(path: "home") }

    @discardableResult
    func file(_ path: String, kilobytes: Int = 4) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: kilobytes * 1024).write(to: url)
        return url
    }

    func app(_ name: String, _ identifier: String, megabytes: Int = 2) throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundleShortVersionString": "1.0"], format: .xml, options: 0)
        let url = root.appending(path: "Applications/\(name).app/Contents/Info.plist")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try plist.write(to: url)
        try file("Applications/\(name).app/Contents/MacOS/\(name)", kilobytes: megabytes * 1024)
    }

    var world: StorageModel.World {
        var world = StorageModel.World()
        world.home = home
        world.disk = root
        world.appFolders = [root.appending(path: "Applications")]
        world.systemLibrary = root.appending(path: "System")
        world.isWholeDiskOpen = { self.isOpen }
        world.volume = { _ in (500_000_000_000, 200_000_000_000) }
        world.running = { self.running }
        world.quit = { self.quit.append($0) }
        world.reveal = { self.revealed.append($0.lastPathComponent) }
        world.openSettings = { self.opened += 1 }
        let removed = removed, held = held, unloaded = unloaded
        world.unload = { unloaded.add($0) }
        // Really removed, but never by way of the Trash of whoever runs the tests.
        world.remove = { urls, way, roots in
            removed.add("\(way.rawValue): " + urls.map(\.lastPathComponent).joined(separator: ", "))
            return Remover.remove(urls.filter { !held.all.contains($0.lastPathComponent) }, way: .forGood, within: roots) + urls.filter { held.all.contains($0.lastPathComponent) }
        }
        return world
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
@Suite(.serialized)
struct StorageModelTests {
    private func model(_ desk: Desk) -> (StorageModel, ModuleContext) {
        let context = ModuleContext(host: ModuleHost(root: .off), directory: desk.root.appending(path: "settings"), pulse: Pulse(), name: "Storage")
        return (StorageModel(context: context, world: desk.world), context)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func nothingIsLookedAtUntilSomebodyAsks() async throws {
        let desk = Desk(), (model, context) = model(desk)
        defer { desk.remove() }
        try desk.file("home/Movies/holiday.mov", kilobytes: 20_000)
        model.start()
        model.attention(true)
        // Coming on screen reads how full the disk is and nothing else.
        #expect(model.headline == Headline(title: "200 GB free of 500 GB.", detail: "A look shows what takes the rest.") && model.map == nil && model.piles == nil && model.apps.isEmpty)
        #expect(context.notes.isEmpty && model.scopes.map(\.title) == ["Space", "Clean", "Apps"] && !model.isSearchable)
        #expect(model.actions.map(\.label) == ["Look at your home folder"])
        model.attention(false)
        context.revoke()
        #expect(context.isClear)
    }

    @Test func nothingIsLookedAtWhileMacOSKeepsTheDiskShut() async throws {
        let desk = Desk(), (model, context) = model(desk)
        defer { desk.remove() }
        try desk.file("home/Movies/holiday.mov", kilobytes: 2_000)
        try desk.file("home/Library/Caches/com.closed.app/data", kilobytes: 1_500)
        try desk.app("Maker", "com.maker.app")
        desk.isOpen = false
        model.start()
        model.attention(true)
        // Every page says the same and offers one thing: the way to the switch.
        let shut = Headline(title: "macOS keeps most of the disk to itself.", detail: "One switch opens it: Full Disk Access.", isAlert: true,
                            offer: .init("Open settings") {})
        for scope in ["space", "clean", "apps"] {
            model.scope = scope
            #expect(!model.isWholeDiskOpen && model.headline == shut && model.actions.map(\.label) == ["Open the settings for Full Disk Access"])
            #expect(!model.isSearchable && !model.handle(.down(extending: false)) && !model.handle(.escape))
        }
        // Whoever asks for a look, the page or the palette: nothing is read, so macOS has nothing to ask.
        model.look(at: desk.home)
        model.lookForJunk()
        model.listApps()
        model.seek("mak")
        for command in model.commands(matching: "mak") { command.run() }
        try? await Task.sleep(for: .milliseconds(120))
        #expect(!model.isScanning && !model.isSurveying && model.map == nil && model.piles == nil && model.apps.isEmpty && context.notes.isEmpty)
        #expect(model.commands(matching: "mak").map(\.title) == ["See where the disk space went", "Add up what could be cleaned"])
        model.headline.offer?.run()
        try #require(model.actions.first).run()
        #expect(desk.opened == 2)

        // The switch is on: the next time the module comes on screen it is as if it had always been.
        desk.isOpen = true
        model.scope = "space"
        model.attention(false)
        model.attention(true)
        #expect(model.isWholeDiskOpen && model.headline == Headline(title: "200 GB free of 500 GB.", detail: "A look shows what takes the rest.") && model.actions.map(\.label) == ["Look at your home folder"])
        try #require(model.actions.first).run()
        await settle { model.map != nil }
        #expect(model.shown?.children.map(\.name) == ["Movies", "Library"])
        // And off again, a look that is asked for notices it without waiting for the next time on screen.
        desk.isOpen = false
        model.scope = "clean"
        model.lookForJunk()
        #expect(!model.isSurveying && !model.isWholeDiskOpen && model.headline == shut && context.notes.isEmpty)
    }

    @Test func cloudFoldersStayOutOfALookUntilTheyAreAskedFor() async throws {
        let desk = Desk(), (model, _) = model(desk)
        defer { desk.remove() }
        try desk.file("home/Movies/holiday.mov", kilobytes: 2_000)
        try desk.file("home/Library/CloudStorage/Drive/kept-here.bin", kilobytes: 3_000)
        model.start()
        model.attention(true)
        model.look(at: desk.home)
        await settle { model.map != nil }
        let without = try #require(model.map)
        #expect(without.clouds == ["Library/CloudStorage"] && without.root.bytes < 2_100 * 1024 && !model.settings.countsClouds)
        #expect(model.shown?.children.first { $0.name == "Library" }?.children.map(\.isCloud) == [true])

        // Asked for, they count with what they keep on this Mac: the picture is taken anew and the choice remembered.
        model.setCountsClouds(true)
        #expect(model.isScanning)
        await settle { !model.isScanning && model.map?.clouds.isEmpty == true }
        #expect((model.map?.root.bytes ?? 0) >= 5_000 * 1024 && self.model(desk).0.settings.countsClouds)
        // Before the first look there is no picture to take anew.
        let fresh = self.model(desk).0
        fresh.setCountsClouds(false)
        #expect(!fresh.isScanning && !fresh.settings.countsClouds)

        // Settings of a version that knew no cloud folders keep what they held.
        try Data(#"{"skipsTrash": true}"#.utf8).write(to: desk.root.appending(path: "settings/storage.json"))
        let old = self.model(desk).0.settings
        #expect(old.skipsTrash && !old.countsClouds)
    }

    @Test func aLookShowsWhereTheRoomWentAndLeadsIntoIt() async throws {
        let desk = Desk(), (model, context) = model(desk)
        defer { desk.remove() }
        try desk.file("home/Movies/holiday.mov", kilobytes: 20_000)
        try desk.file("home/Projects/app/build/big.o", kilobytes: 3_000)
        try desk.file("home/Projects/site/bundle.js", kilobytes: 1_500)
        try desk.file("home/notes.txt", kilobytes: 12)
        model.start()
        model.attention(true)
        try #require(model.actions.first).run()
        #expect(model.isScanning && context.notes == ["Looks at where the room on the disk went"] && model.headline.title == "Looking where the room went.")
        #expect(model.actions.map(\.label) == ["Stop looking"])
        await settle { model.map != nil }
        #expect(!model.isScanning && context.notes.isEmpty)
        #expect(model.headline == Headline(title: "home takes 25.1 MB.", detail: "200 GB free of 500 GB.") && model.shown?.children.map(\.name) == ["Movies", "Projects"])
        #expect(model.location()?.path == desk.home.path && model.actions.map(\.label) == ["Look again"])

        // The arrow keys walk the list; Return goes into what is picked, ⌘Return shows it in the Finder.
        #expect(model.handle(.down(extending: false)) && model.pickedNode?.name == "Movies" && model.handle(.down(extending: false)) && model.handle(.down(extending: false)))
        #expect(model.pickedNode?.name == "Projects" && model.actions.map(\.label) == ["Look again", "Show Projects in the Finder", "Open Projects"])
        try #require(model.actions.last).run()
        #expect(model.trail.map(\.name) == ["home", "Projects"] && model.picked == nil, "a new folder starts without a pick")
        #expect(model.handle(.up(extending: false)) && model.pickedNode?.name == "site" && model.handle(.escape) && model.picked == nil && model.handle(.escape) && model.trail.count == 1)

        // Into a folder, and back up with Esc, one folder at a time.
        let projects = try #require(model.shown?.children.last)
        model.enter(projects)
        #expect(model.headline == Headline(title: "Projects takes 4.6 MB.", detail: "18 % of home.") && model.trail.map(\.name) == ["home", "Projects"])
        let app = try #require(model.shown?.children.first)
        model.enter(app)
        #expect(model.location(of: app.children[0])?.path == desk.home.appending(path: "Projects/app/build").path)
        model.reveal(app.children[0])
        #expect(desk.revealed == ["build"])
        // A file cannot be entered, and neither can something that is not in the folder shown.
        model.enter(projects)
        #expect(model.trail.count == 3 && model.handle(.escape) && model.trail.count == 2 && model.handle(.escape) && model.trail.count == 1 && !model.handle(.escape))

        // Something that goes to the Trash leaves the map, and every folder above it gets lighter.
        model.enter(projects)
        let site = try #require(model.shown?.children.last)
        model.trash(site)
        #expect(desk.removed.all == ["trash: site"] && !FileManager.default.fileExists(atPath: desk.home.appending(path: "Projects/site").path))
        #expect(model.shown?.children.map(\.name) == ["app"] && model.shown?.bytes == 3_000 * 1024 && model.trail[0].bytes == 23_012 * 1024)
        #expect(model.headline == Headline(title: "site is in the Trash.", detail: "1.5 MB are free once the Trash is emptied."))
        // What macOS holds stays, in the map as on the disk.
        desk.held.add("app")
        model.trash(try #require(model.shown?.children.first))
        #expect(model.shown?.children.map(\.name) == ["app"] && model.headline == Headline(title: "app stayed where it is.", detail: "macOS holds it, or it is in use.", isAlert: true))

        // A look that is stopped shows nothing new.
        model.look(at: desk.root)
        model.stopLooking()
        try? await Task.sleep(for: .milliseconds(120))
        #expect(!model.isScanning && model.trail.first?.name == "home" && context.notes.isEmpty)
    }

    @Test func whatCanGoIsAddedUpFirstAndCleanedOnTheSecondPress() async throws {
        let desk = Desk(), (model, context) = model(desk)
        defer { desk.remove() }
        try desk.file("home/Library/Developer/Xcode/DerivedData/App-abc/Build/app.o", kilobytes: 3_000)
        try desk.file("home/Library/Caches/com.closed.app/data", kilobytes: 1_500)
        try desk.file("home/Library/Caches/com.open.app/data", kilobytes: 1_500)
        try desk.file("home/.m2/repository/lib.jar", kilobytes: 2_000)
        try desk.file("home/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", kilobytes: 4_000)
        try desk.file("home/Documents/thesis.pdf", kilobytes: 900)
        desk.running = [("com.open.app", "Open")]
        model.start()
        model.scope = "clean"
        model.attention(true)
        #expect(model.headline == Headline(title: "What can go without being missed?", detail: "A look adds it up and changes nothing."))
        try #require(model.actions.first).run()
        #expect(model.isSurveying && context.notes == ["Adds up what could be cleaned"])
        await settle { model.piles != nil }
        // What comes back quickly is ticked; what costs a long download is not, and Docker's disk never.
        #expect(model.piles?.map(\.id) == ["xcode", "caches", "builds", "docker"] && model.ticked == ["xcode", "caches"] && context.notes.isEmpty)
        #expect(model.piles?[1].items.map(\.url.lastPathComponent) == ["com.closed.app"], "the cache of an app that runs stays")
        #expect(model.headline == Headline(title: "4.6 MB can go.", detail: "Of 6.7 MB that come back by themselves when needed."))
        let piles = try #require(model.piles)
        model.toggle(piles[3])
        model.toggle(piles[2])
        #expect(model.ticked == ["xcode", "caches", "builds"] && model.selectedBytes == 6_500 * 1024)
        model.toggle(piles[2])
        model.toggleOpen(piles[0])
        #expect(model.opened == ["xcode"])

        // The first press only asks. Nothing is gone, and the question goes away by itself.
        let clean = try #require(model.actions.last)
        #expect(clean.label == "Clean 4.6 MB" && model.actions.first?.label == "Look again")
        clean.run()
        #expect(model.isArmed && desk.removed.all.isEmpty && model.headline == Headline(title: "Really clean 4.6 MB?", detail: "It goes to the Trash. Press again.", isAlert: true))
        #expect(model.actions.last?.label == "Press again to clean 4.6 MB")
        model.toggle(piles[1])
        #expect(!model.isArmed, "a change of mind takes the question back")
        model.toggle(piles[1])
        model.clean()
        model.clean()
        await settle { model.headline.title == "4.6 MB moved to the Trash." }
        #expect(desk.removed.all == ["trash: App-abc, com.closed.app"] && model.headline.detail == "The room is free once the Trash is emptied.")
        #expect(!FileManager.default.fileExists(atPath: desk.home.appending(path: "Library/Caches/com.closed.app").path))
        #expect(FileManager.default.fileExists(atPath: desk.home.appending(path: "Library/Caches/com.open.app/data").path))
        #expect(FileManager.default.fileExists(atPath: desk.home.appending(path: "Documents/thesis.pdf").path) && FileManager.default.fileExists(atPath: desk.home.appending(path: ".m2/repository/lib.jar").path))
        // It looks again by itself: what went is no longer listed, and what was not ticked still is not.
        await settle { model.piles?.map(\.id) == ["builds", "docker"] && !model.isSurveying }
        #expect(model.ticked.isEmpty && model.headline.title == "4.6 MB moved to the Trash.")

        // Without the Trash it says so before and after, and the choice is remembered.
        model.setSkipsTrash(true)
        #expect(self.model(desk).0.settings.skipsTrash)
        model.toggle(try #require(model.piles?.first))
        model.clean()
        #expect(model.headline == Headline(title: "Really clean 2 MB?", detail: "It is gone for good. Press again.", isAlert: true))
        desk.held.add("repository")
        model.clean()
        await settle { model.headline.title == "Zero KB freed." }
        #expect(model.headline == Headline(title: "Zero KB freed.", detail: "Gone for good. 1 thing stayed: in use, or held by macOS.", isAlert: true) && desk.removed.all.last == "forGood: repository")
    }

    @Test func anAppGoesWithWhatItLeftBehind() async throws {
        let desk = Desk(), (model, context) = model(desk)
        defer { desk.remove() }
        try desk.app("Maker", "com.maker.app", megabytes: 3)
        try desk.app("Other", "org.other.tool", megabytes: 1)
        for path in ["Application Support/Maker/data.db", "Caches/com.maker.app/blob", "Preferences/com.maker.app.plist", "Preferences/org.other.tool.plist"] {
            try desk.file("home/Library/\(path)", kilobytes: 500)
        }
        try desk.file("System/LaunchDaemons/com.maker.app.helper.plist")
        let agent = desk.home.appending(path: "Library/LaunchAgents/com.maker.app.agent.plist")
        try FileManager.default.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.maker.app.agent", "ProgramArguments": ["/usr/bin/true"]], format: .xml, options: 0).write(to: agent)
        model.start()
        model.attention(true)
        #expect(model.apps.isEmpty && context.notes.isEmpty, "the apps are read when their page is opened")
        // Or when somebody types into the palette, where an app is found by its name. Their sizes wait for the page.
        model.seek("")
        #expect(model.commands(matching: "mak").count == 2)
        model.seek("mak")
        await settle { model.apps.count == 2 }
        #expect(model.commands(matching: "mak").map(\.title).last == "Uninstall Other" && model.sizes.isEmpty)
        model.scope = "apps"
        await settle { model.apps.count == 2 && model.sizes.count == 2 }
        #expect(model.apps.map(\.name) == ["Maker", "Other"] && model.isSearchable && model.prompt == "Search apps" && context.notes.isEmpty)
        #expect(model.headline == Headline(title: "2 apps can go.", detail: "Each with what it left in the Library.") && model.actions.isEmpty)
        model.query = "oth"
        #expect(model.listed.map(\.name) == ["Other"])
        model.query = ""

        // The arrow keys pick an app, and what it left behind is looked for.
        #expect(model.handle(.down(extending: false)) && model.chosenApp?.name == "Maker")
        await settle { !model.isLookingForLeftovers }
        #expect(model.leftovers.map(\.url.lastPathComponent) == ["Maker", "com.maker.app", "com.maker.app.plist", "com.maker.app.agent.plist", "com.maker.app.helper.plist"])
        #expect(model.going.count == 4 && model.headline == Headline(title: "Maker", detail: "4.7 MB with 4 leftovers."))
        // One of them is kept; the one in the Library of the whole Mac is never ours to remove.
        model.toggle(model.leftovers[2])
        model.toggle(model.leftovers[4])
        #expect(model.going.map(\.url.lastPathComponent) == ["Maker", "com.maker.app", "com.maker.app.agent.plist"] && model.headline.detail == "4.2 MB with 3 leftovers.")

        // A running app is not removed from under itself.
        desk.running = [("com.maker.app", "Maker")]
        try #require(model.actions.first).run()
        #expect(model.headline == Headline(title: "Maker is running.", detail: "Quit it first: an app that runs writes its files right back.", isAlert: true, offer: .init("Quit it") {}))
        #expect(!model.isArmed && desk.removed.all.isEmpty)
        model.headline.offer?.run()
        #expect(desk.quit == ["com.maker.app"])
        desk.running = []

        // The first press asks, the second one removes: the app and what goes with it, nothing else.
        model.uninstall()
        #expect(model.isArmed && model.headline == Headline(title: "Really remove Maker?", detail: "It goes to the Trash, 4.2 MB in all. Press again.", isAlert: true))
        #expect(desk.unloaded.all.isEmpty, "nothing is touched before the second press")
        #expect(model.actions.first?.label == "Press again to remove Maker")
        model.uninstall()
        await settle { model.headline.title == "Maker is in the Trash." }
        #expect(desk.removed.all == ["trash: Maker.app, Maker, com.maker.app, com.maker.app.agent.plist"] && model.headline.detail == "4.2 MB with 3 leftovers.")
        // The job launchd may still have loaded was taken out by the name its own file gives it.
        #expect(desk.unloaded.all == ["com.maker.app.agent"])
        #expect(model.apps.map(\.name) == ["Other"] && model.chosen == nil && model.leftovers.isEmpty)
        let library = desk.home.appending(path: "Library")
        #expect(!FileManager.default.fileExists(atPath: desk.root.appending(path: "Applications/Maker.app").path) && !FileManager.default.fileExists(atPath: library.appending(path: "Caches/com.maker.app").path))
        #expect(FileManager.default.fileExists(atPath: library.appending(path: "Preferences/com.maker.app.plist").path), "what was kept is still there")
        #expect(FileManager.default.fileExists(atPath: library.appending(path: "Preferences/org.other.tool.plist").path) && FileManager.default.fileExists(atPath: desk.root.appending(path: "System/LaunchDaemons/com.maker.app.helper.plist").path))

        // An app the user cannot remove stays, and nothing is said to be gone.
        let other = try #require(model.apps.first)
        model.choose(other)
        await settle { !model.isLookingForLeftovers }
        desk.held.add("Other.app")
        model.uninstall()
        model.uninstall()
        await settle { model.headline.isAlert }
        #expect(model.headline == Headline(title: "Other itself stayed.", detail: "It belongs to the administrator. The Finder removes it with your password.", isAlert: true, offer: .init("Show") {}))
        #expect(model.apps.count == 1 && model.handle(.escape) && model.chosen == nil && !model.handle(.escape))
        // The palette leads to an app by its name.
        #expect(model.commands(matching: "").map(\.title) == ["See where the disk space went", "Add up what could be cleaned"])
        try #require(model.commands(matching: "oth").last).run()
        #expect(model.chosenApp?.name == "Other" && model.area == .apps)
    }
}
