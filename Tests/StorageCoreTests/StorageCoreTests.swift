import CoreGraphics
import Foundation
import Testing
@testable import StorageCore

/// A folder of its own for each test, with files of a given size in it.
private struct Tree {
    let root = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    @discardableResult
    func file(_ path: String, kilobytes: Int = 4, daysOld: Int = 0) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: kilobytes * 1024).write(to: url)
        if daysOld > 0 { try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(daysOld) * 86_400)], ofItemAtPath: url.path) }
        return url
    }

    /// What `du` says the folder takes, in bytes: the measure the walk has to agree with.
    func du(_ path: String = "") throws -> Int64 {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk", root.appending(path: path).path]
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (Int64(text.split(separator: "\t").first ?? "") ?? -1) * 1024
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

struct DiskTests {
    @Test func aFolderTakesTheRoomDuSaysItTakes() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("a/one.bin", kilobytes: 64)
        try tree.file("a/deep/er/two.bin", kilobytes: 300)
        let three = try tree.file("b/three.bin", kilobytes: 8)
        #expect(Disk.size(of: tree.root) == (try tree.du()) && Disk.size(of: tree.root) >= 372 * 1024)
        #expect(Disk.size(of: three) == 8 * 1024 && Disk.size(of: tree.root.appending(path: "missing")) == 0)
        // A second name for the same file takes no second room, and a link is not followed out of the folder.
        try FileManager.default.linkItem(at: three, to: tree.root.appending(path: "b/three-again.bin"))
        try FileManager.default.createSymbolicLink(at: tree.root.appending(path: "b/elsewhere"), withDestinationURL: URL(fileURLWithPath: "/usr/share"))
        #expect(Disk.size(of: tree.root) == (try tree.du()) && Disk.size(of: tree.root.appending(path: "b")) < 64 * 1024)
        // A look that is called off ends early.
        var asked = 0
        _ = Disk.size(of: URL(fileURLWithPath: "/usr/share")) {
            asked += 1
            return true
        }
        #expect(asked == 1)
        let fresh = try tree.file("c/fresh.log"), old = try tree.file("d/old.log", daysOld: 30)
        #expect(abs((Disk.newest(in: fresh.deletingLastPathComponent()) ?? 0) - Int(Date().timeIntervalSince1970)) < 60)
        #expect(Int(Date().timeIntervalSince1970) - (Disk.newest(in: old.deletingLastPathComponent()) ?? 0) > 29 * 86_400 && Disk.newest(in: tree.root.appending(path: "missing")) == nil)
        let volume = try #require(Disk.volume(of: tree.root))
        #expect(volume.total > volume.free && volume.free > 0)
        #expect(Bytes.text(12_400_000_000) == "12.4 GB" && Bytes.text(3_500_000) == "3.5 MB" && Bytes.text(4096) == "4 KB" && Bytes.text(-5) == "Zero KB")
    }

    @Test func aWalkFetchesNothingFromACloudAndLeavesTheThreadAsItWas() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("a/one.bin")
        let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        var during: [Int32] = []
        Disk.walk(tree.root) { _ in
            during.append(getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD))
            return true
        }
        // For as long as it lasts, the thread asks macOS to download nothing.
        #expect(during.count == 5 && during.allSatisfy { $0 == IOPOL_MATERIALIZE_DATALESS_FILES_OFF })
        #expect(getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD) == before)
    }
}

struct AccessTests {
    @Test func theDiskIsOpenWhenAListOnlySuchAnAppMayReadOpens() throws {
        let tree = Tree()
        defer { tree.remove() }
        let list = try tree.file("TCC.db"), missing = tree.root.appending(path: "none.db").path
        #expect(Access.canOpen(anyOf: [list.path]) && Access.canOpen(anyOf: [missing, list.path]), "an account without a list of its own has the Mac's")
        #expect(!Access.canOpen(anyOf: [missing]) && !Access.canOpen(anyOf: []))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: list.path)
        #expect(!Access.canOpen(anyOf: [list.path]))
        #expect(Access.lists.count == 2 && Access.lists.allSatisfy { $0.hasSuffix("/Library/Application Support/com.apple.TCC/TCC.db") })
    }
}

struct SpaceTests {
    @Test func theMapKeepsWhatIsLargeAndSumsUpTheRest() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("movies/holiday.mov", kilobytes: 20_000)
        try tree.file("projects/app/build/big.o", kilobytes: 1_500)
        try tree.file("projects/app/notes.txt", kilobytes: 12)
        try tree.file("small/a.txt", kilobytes: 40)
        try tree.file("readme.txt", kilobytes: 8)
        let map = try #require(SpaceScan.look(at: tree.root))
        #expect(map.root.bytes == (try tree.du()) && map.root.isFolder && map.shut.isEmpty)
        #expect(map.entries == 11, "six folders and five files")
        // Largest first; a folder under a megabyte and a small file get no line and count as the rest.
        #expect(map.root.children.map(\.name) == ["movies", "projects"] && map.root.rest == 48 * 1024)
        let movies = map.root.children[0], app = try #require(map.root.children[1].children.first)
        #expect(movies.children.map(\.name) == ["holiday.mov"] && movies.children[0].isFolder == false && movies.rest == 0)
        #expect(app.name == "app" && app.children.map(\.name) == ["build"] && app.rest == 12 * 1024 && app.children[0].children.isEmpty)
        // A single file can be looked at as well, and a look that is called off has no result.
        let single = try #require(SpaceScan.look(at: tree.root.appending(path: "readme.txt")))
        #expect(single.root.bytes == 8 * 1024 && !single.root.isFolder && single.entries == 1)
        #expect(SpaceScan.look(at: URL(fileURLWithPath: "/usr/share"), isCancelled: { true }) == nil)
    }

    @Test func aFolderMacOSKeepsShutIsNamedInsteadOfPassedOver() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("open/file.bin", kilobytes: 2_000)
        let locked = try tree.file("private/mail/letters.db", kilobytes: 100).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let map = try #require(SpaceScan.look(at: tree.root))
        #expect(map.shut == ["private/mail"])
        // It stays in the list whatever its size: it is what explains the gap.
        let folder = try #require(map.root.children.first { $0.name == "private" }?.children.first)
        #expect(folder.name == "mail" && folder.isShut && folder.bytes == 0)
    }

    @Test func aCloudFolderIsListedAndNeitherEnteredNorCounted() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("home/Movies/film.mov", kilobytes: 2_000)
        try tree.file("home/Library/CloudStorage/Drive/kept-here.bin", kilobytes: 3_000)
        try tree.file("home/Library/Mobile Documents/notes/draft.txt", kilobytes: 40)
        // A look that went in would run into this folder and name it as shut.
        let sealed = try tree.file("home/Library/CloudStorage/Drive/sealed/x.bin").deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sealed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sealed.path) }
        let home = tree.root.appending(path: "home")

        let counted = try #require(SpaceScan.look(at: home)), whole = try tree.du("home")
        #expect(counted.clouds.isEmpty && counted.shut == ["Library/CloudStorage/Drive/sealed"] && counted.root.bytes == whole)
        let passed = try #require(SpaceScan.look(at: home, passing: SpaceScan.clouds(of: home, seenFrom: home)))
        #expect(passed.clouds.sorted() == ["Library/CloudStorage", "Library/Mobile Documents"] && passed.shut.isEmpty)
        #expect(counted.root.bytes - passed.root.bytes >= 3_040 * 1024 && passed.root.bytes >= 2_000 * 1024)
        // Both stay in the list, and so does the way to them: they explain what the sum lacks.
        let library = try #require(passed.root.children.first { $0.name == "Library" })
        #expect(library.holdsShut && library.children.map(\.name).sorted() == ["CloudStorage", "Mobile Documents"])
        #expect(library.children.allSatisfy { $0.isCloud && $0.children.isEmpty && !$0.isShut && $0.bytes < 64 * 1024 })
        // A folder of the same name anywhere else is a folder like any other.
        try tree.file("home/Backup/Library/CloudStorage/copy.bin", kilobytes: 1_200)
        let again = try #require(SpaceScan.look(at: home, passing: SpaceScan.clouds(of: home, seenFrom: home)))
        #expect(again.clouds.count == 2 && again.root.children.contains { $0.name == "Backup" && $0.bytes >= 1_200 * 1024 })

        // On the data volume a home folder comes with the volume in front; from the top or from itself, as it is.
        let jo = URL(fileURLWithPath: "/Users/jo")
        #expect(SpaceScan.clouds(of: jo, seenFrom: URL(fileURLWithPath: "/System/Volumes/Data"))
            == ["/System/Volumes/Data/Users/jo/Library/CloudStorage", "/System/Volumes/Data/Users/jo/Library/Mobile Documents"])
        #expect(SpaceScan.clouds(of: jo, seenFrom: URL(fileURLWithPath: "/")) == ["/Users/jo/Library/CloudStorage", "/Users/jo/Library/Mobile Documents"])
        #expect(SpaceScan.clouds(of: jo, seenFrom: jo) == SpaceScan.clouds(of: jo, seenFrom: URL(fileURLWithPath: "/Users")))
    }

    @Test func tilesFillTheirRectangleInProportion() {
        let sizes: [Double] = [6, 6, 4, 3, 2, 2, 1], rect = CGRect(x: 10, y: 20, width: 600, height: 400)
        let tiles = Treemap.tiles(for: sizes, in: rect)
        #expect(tiles.count == 7)
        for (size, tile) in zip(sizes, tiles) {
            #expect(abs(tile.width * tile.height - size / 24 * 240_000) < 1 && rect.insetBy(dx: -0.01, dy: -0.01).contains(tile))
            // Close to squares: nothing is a sliver.
            #expect(max(tile.width / tile.height, tile.height / tile.width) < 3)
        }
        for first in tiles.indices {
            for second in tiles.indices where second > first {
                let overlap = tiles[first].intersection(tiles[second])
                #expect(overlap.isNull || overlap.width * overlap.height < 0.01)
            }
        }
        // Something of no size gets no tile and takes nothing from the others.
        #expect(Treemap.tiles(for: [3, 0, 1], in: rect)[1] == .zero && Treemap.tiles(for: [5], in: rect) == [rect])
        #expect(Treemap.tiles(for: [], in: rect).isEmpty && Treemap.tiles(for: [1, 2], in: .zero) == [.zero, .zero] && Treemap.tiles(for: [0, 0], in: rect) == [.zero, .zero])
    }
}

struct CleanerTests {
    @Test func aLookFindsWhatComesBackByItselfAndLeavesTheRest() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("Library/Developer/Xcode/DerivedData/App-abc/Build/app.o", kilobytes: 900)
        try tree.file("Library/Developer/Xcode/DerivedData/Lib-def/Index/store", kilobytes: 300)
        try tree.file("Library/Developer/Xcode/Archives/App.xcarchive/app", kilobytes: 500)
        try tree.file("Library/Caches/com.maker.app/data", kilobytes: 1_100)
        try tree.file("Library/Caches/com.busy.app/data", kilobytes: 600)
        try tree.file("Library/Caches/BusySoftware/Busy-Browser/data", kilobytes: 600)
        try tree.file("Library/Caches/com.apple.Safari/data", kilobytes: 800)
        try tree.file("Library/Caches/CloudKit/data", kilobytes: 700)
        try tree.file("Library/Caches/familycircled/data", kilobytes: 700)
        try tree.file("Library/Caches/Homebrew/downloads/formula.tar.gz", kilobytes: 2_000)
        try tree.file(".npm/_cacache/content/blob", kilobytes: 400)
        try tree.file(".npm/config", kilobytes: 4)
        try tree.file("Library/Logs/Old App/app.log", kilobytes: 1_200, daysOld: 40)
        try tree.file("Library/Logs/com.apple.agent/agent.log", kilobytes: 1_200, daysOld: 40)
        try tree.file("Library/Logs/Fresh App/app.log", kilobytes: 100)
        try tree.file("Library/Logs/Fresh App/older.log", kilobytes: 100, daysOld: 40)
        try tree.file("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", kilobytes: 3_000)
        try tree.file("Documents/thesis.pdf", kilobytes: 5_000)

        let busy = Cleaner.busy([("com.busy.app", "Busy Browser"), ("org.tiny.x", "X")])
        #expect(busy == ["com.busy.app", "busy", "org.tiny.x"], "a name of a letter or two says nothing")
        let piles = Cleaner.survey(home: tree.root, busy: busy)
        #expect(piles.map(\.id) == ["xcode", "packages", "caches", "logs", "docker"])
        #expect(piles[0].items.map(\.url.lastPathComponent) == ["App-abc", "Lib-def"] && piles[0].bytes == 1_200 * 1024, "largest first, archives are not build data")
        #expect(piles[1].items.map(\.url.lastPathComponent) == ["Homebrew", "_cacache"] && piles[1].bytes == 2_400 * 1024)
        // The system's caches stay, with Apple's prefix or without, and so do those of package
        // managers and of an app that is running, under its identifier and under its maker's name.
        #expect(piles[2].items.map(\.url.lastPathComponent) == ["com.maker.app"])
        // A log folder counts as old only if nothing in it was written to lately; the system's stay.
        #expect(piles[3].items.map(\.url.lastPathComponent) == ["Old App"])
        // What does not add up to a megabyte is not worth a line.
        try FileManager.default.removeItem(at: tree.root.appending(path: "Library/Logs/Old App"))
        try tree.file("Library/Logs/Old App/app.log", kilobytes: 100, daysOld: 40)
        #expect(Cleaner.survey(home: tree.root, busy: busy).map(\.id) == ["xcode", "packages", "caches", "docker"])
        #expect(piles[4].source.isShownOnly && !piles[4].source.isSuggested && piles[4].bytes == 3_000 * 1024)
        #expect(piles.prefix(4).allSatisfy { $0.source.isSuggested && !$0.source.isShownOnly })
        // Removing is confined to the folders the things lie in.
        #expect(Cleaner.roots(of: piles[1].source, home: tree.root).map(\.lastPathComponent).prefix(2) == ["Caches", "Caches"])
        #expect(Cleaner.roots(of: piles[0].source, home: tree.root).map(\.path) == [tree.root.appending(path: "Library/Developer/Xcode/DerivedData").path])
        #expect(Cleaner.survey(home: tree.root.appending(path: "nobody")).isEmpty)
        #expect(Set(Cleaner.sources.map(\.id)).count == Cleaner.sources.count)
    }
}

struct LeftoverTests {
    private func app(_ tree: Tree, _ name: String, _ identifier: String) throws -> AppBundle {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundleShortVersionString": "2.1"], format: .xml, options: 0)
        let url = tree.root.appending(path: "Applications/\(name).app/Contents/Info.plist")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try plist.write(to: url)
        return AppBundle(url: tree.root.appending(path: "Applications/\(name).app"), name: name, identifier: identifier, version: "2.1")
    }

    @Test func theAppsOfAFolderAreListedWithoutApplesOwn() throws {
        let tree = Tree()
        defer { tree.remove() }
        let maker = try app(tree, "Maker", "com.maker.app")
        _ = try app(tree, "Notes", "com.apple.Notes")
        _ = try app(tree, "alpha", "org.alpha.tool")
        try tree.file("Applications/readme.txt")
        let apps = Leftovers.apps(in: [tree.root.appending(path: "Applications"), tree.root.appending(path: "missing")])
        #expect(apps.map(\.name) == ["alpha", "Maker"] && apps[1].identifier == maker.identifier && apps[1].version == "2.1")
        #expect(Leftovers.apps(in: [tree.root.appending(path: "Applications")], except: "org.alpha.tool").map(\.name) == ["Maker"], "the app that asks is not on its own list")
        // A bundle whose name is there but empty is called by its file.
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.blank.app", "CFBundleDisplayName": "", "CFBundleName": " "], format: .xml, options: 0)
        try FileManager.default.createDirectory(at: tree.root.appending(path: "Applications/Blank Sheet.app/Contents"), withIntermediateDirectories: true)
        try plist.write(to: tree.root.appending(path: "Applications/Blank Sheet.app/Contents/Info.plist"))
        #expect(Leftovers.apps(in: [tree.root.appending(path: "Applications")]).map(\.name) == ["alpha", "Blank Sheet", "Maker"])
        #expect(apps[1].url.lastPathComponent == "Maker.app")
    }

    @Test func whatAnAppLeftBehindIsFoundByItsIdentifierAndItsName() throws {
        let tree = Tree()
        defer { tree.remove() }
        let maker = try app(tree, "Maker", "com.maker.app"), pro = try app(tree, "Maker Pro", "com.maker.app.pro")
        for path in ["Application Support/MakerSoft/Maker/profile.db", "Application Support/MakerSoft/Maker-Pro/profile.db", "Application Support/Elsewhere/Maker/data.db",
                     "Caches/MakerSoft/com.maker.app/blob", "Application Support/Maker/data.db", "Application Support/Makers/data.db", "Application Support/com.maker.app/state", "Caches/com.maker.app/blob",
                     "Preferences/com.maker.app.plist", "Preferences/com.maker.app.pro.plist", "Preferences/com.makerspace.plist", "Preferences/ByHost/com.maker.app.ABC.plist",
                     "Saved Application State/com.maker.app.savedState/windows.plist", "Group Containers/group.com.maker.app/shared", "Containers/com.maker.app/Data/file",
                     "LaunchAgents/com.maker.app.agent.plist", "Logs/Maker/run.log", "Preferences/Maker.plist"] {
            try tree.file("Library/\(path)")
        }
        try tree.file("System/LaunchDaemons/com.maker.app.helper.plist")
        try tree.file("System/Application Support/Maker/shared.db")
        let library = tree.root.appending(path: "Library"), system = tree.root.appending(path: "System")
        let found = Leftovers.find(for: maker, among: [maker, pro], library: library, system: system)
        #expect(found.filter { !$0.isSystemWide }.map { $0.place + "/" + $0.url.lastPathComponent }.sorted() == [
            "Application Support/Maker", "Application Support/MakerSoft/Maker", "Application Support/com.maker.app", "Caches/MakerSoft/com.maker.app", "Caches/com.maker.app",
            "Containers/com.maker.app", "Group Containers/group.com.maker.app",
            "LaunchAgents/com.maker.app.agent.plist", "Logs/Maker", "Preferences/ByHost/com.maker.app.ABC.plist", "Preferences/com.maker.app.plist",
            "Saved Application State/com.maker.app.savedState",
        ])
        // In the Library of the whole Mac only the identifier counts, and what lies there is marked.
        #expect(found.filter(\.isSystemWide).map(\.url.lastPathComponent) == ["com.maker.app.helper.plist"])
        // The other app of the same maker keeps what is its own, and gets it when it is the one that goes:
        // in the maker's folder the part called like it, never the folder itself.
        #expect(Leftovers.find(for: pro, among: [maker, pro], library: library, system: system).map(\.url.lastPathComponent).sorted() == ["Maker-Pro", "com.maker.app.pro.plist"])
        // "Chrome" in "Google" is Google Chrome's; "Drive" next to it is not.
        let chrome = AppBundle(url: URL(fileURLWithPath: "/Applications/Google Chrome.app"), name: "Google Chrome", identifier: "com.google.Chrome")
        #expect(Leftovers.isMaker("Google", of: chrome) && Leftovers.isPart("Chrome", of: chrome, in: "Google") && !Leftovers.isPart("Drive", of: chrome, in: "Google"))
        #expect(!Leftovers.isMaker("Elsewhere", of: maker) && !Leftovers.isMaker("Common", of: AppBundle(url: chrome.url, name: "X", identifier: "com.x.app")))
        // The word that names the app is not the maker's: another browser's folder is not Brave's.
        let brave = AppBundle(url: URL(fileURLWithPath: "/Applications/Brave Browser.app"), name: "Brave Browser", identifier: "com.brave.Browser")
        #expect(Leftovers.isMaker("BraveSoftware", of: brave) && !Leftovers.isMaker("TorBrowser-Data", of: brave) && Leftovers.isPart("Brave-Browser", of: brave, in: "BraveSoftware"))
        #expect(!Leftovers.isMaker("Maker", of: AppBundle(url: chrome.url, name: "Maker", identifier: "maker.app")), "two words name no maker")
        // With the other one not installed, its settings count as this app's: they begin with its identifier.
        #expect(Leftovers.find(for: maker, among: [maker], library: library, system: system).contains { $0.url.lastPathComponent == "com.maker.app.pro.plist" })
        #expect(Leftovers.isOwned("COM.Maker.App.plist", by: "com.maker.app") && !Leftovers.isOwned("com.maker.application", by: "com.maker.app"))
        // A launch agent says by which name launchd knows it; anything else says nothing.
        let job = tree.root.appending(path: "Library/LaunchAgents/com.maker.app.agent.plist")
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.maker.agent", "RunAtLoad": true], format: .xml, options: 0).write(to: job)
        #expect(Leftovers.label(of: job) == "com.maker.agent" && Leftovers.label(of: library.appending(path: "Preferences/com.maker.app.plist")) == nil)
        #expect(Leftovers.label(of: library.appending(path: "Caches/com.maker.app/blob")) == nil && Leftovers.label(of: tree.root.appending(path: "missing.plist")) == nil)
        // An identifier of one word owns nothing, and one of two words only the thing itself:
        // it could as well be the maker of other apps.
        #expect(!Leftovers.isOwned("com.maker.app.plist", by: "com") && !Leftovers.isOwned("maker", by: "maker") && !Leftovers.isOwned("com..plist", by: "com."))
        #expect(Leftovers.isOwned("com.maker", by: "com.maker") && Leftovers.isOwned("com.maker.plist", by: "com.maker") && !Leftovers.isOwned("com.maker.other.plist", by: "com.maker"))
        #expect(!Leftovers.isOwned("group.com.maker", by: "com.maker"))
    }
}

struct RemoverTests {
    @Test func nothingIsRemovedOutsideOfTheFoldersThatWereNamed() throws {
        let tree = Tree()
        defer { tree.remove() }
        let cache = try tree.file("Caches/app/blob", kilobytes: 8).deletingLastPathComponent(), keep = try tree.file("Documents/thesis.pdf")
        let sibling = try tree.file("Caches2/other/blob").deletingLastPathComponent(), roots = [tree.root.appending(path: "Caches")]
        #expect(Remover.isAllowed(cache, within: roots) && !Remover.isAllowed(roots[0], within: roots) && !Remover.isAllowed(keep, within: roots))
        #expect(!Remover.isAllowed(sibling, within: roots), "a folder whose name merely begins the same is another folder")
        #expect(!Remover.isAllowed(tree.root.appending(path: "Caches/../Documents/thesis.pdf"), within: roots), "however the path is spelled")
        #expect(!Remover.isAllowed(cache, within: [URL(fileURLWithPath: "/")]) && !Remover.isAllowed(cache, within: []))

        // A link goes as a link: what it points to stays.
        let link = tree.root.appending(path: "Caches/link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: keep.deletingLastPathComponent())
        let failed = Remover.remove([cache, link, keep, sibling, tree.root.appending(path: "Caches/missing")], way: .forGood, within: roots)
        #expect(failed.map(\.lastPathComponent) == ["thesis.pdf", "other", "missing"])
        #expect(!FileManager.default.fileExists(atPath: cache.path) && FileManager.default.fileExists(atPath: keep.path) && FileManager.default.fileExists(atPath: sibling.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil && FileManager.default.fileExists(atPath: roots[0].path))
    }
}
