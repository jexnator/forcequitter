import CoreGraphics
import Foundation
import os
import Testing
@testable import StorageCore

/// A folder of its own for each test, with files of a given size in it.
private struct Tree {
    let root = Disk.real(FileManager.default.temporaryDirectory).appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    @discardableResult
    func file(_ path: String, kilobytes: Int = 4, daysOld: Int = 0) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: kilobytes * 1024).write(to: url)
        if daysOld > 0 { try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(daysOld) * 86_400)], ofItemAtPath: url.path) }
        return url
    }

    /// A file that takes its room without anything being written: large ones cost no time that way.
    @discardableResult
    func large(_ path: String, megabytes: Int) throws -> URL {
        let url = try file(path, kilobytes: 0), handle = open(url.path, O_WRONLY)
        defer { close(handle) }
        var room = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: off_t(megabytes) * 1_048_576, fst_bytesalloc: 0)
        try #require(fcntl(handle, F_PREALLOCATE, &room) == 0 && ftruncate(handle, room.fst_length) == 0)
        return url
    }

    /// Sets when something was last written to, in days from now.
    func date(_ path: String, days: Int) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(days) * 86_400)], ofItemAtPath: root.appending(path: path).path)
    }

    /// Paths as they read in a test: from the root of the tree on.
    func short(_ url: URL) -> String { String(url.path.dropFirst(root.path.count + 1)) }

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
        // With the size comes when anything in it was last written to. Many things are measured
        // at once, and what belongs together is added up.
        let fresh = try tree.file("c/fresh.log"), old = try tree.file("d/old.log", daysOld: 30), missing = tree.root.appending(path: "missing"), now = Int(Date().timeIntervalSince1970)
        #expect(abs((Disk.measure(fresh.deletingLastPathComponent()).newest ?? 0) - now) < 60 && Disk.measure(missing).newest == nil)
        let sizes = Disk.measure([[old], [fresh, old, missing], [], [missing]]) { false }
        #expect(sizes.map(\.bytes) == [4096, 8192, 0, 0] && now - (sizes[0].newest ?? 0) > 29 * 86_400 && now - (sizes[1].newest ?? 0) < 60 && sizes[2].newest == nil)
        #expect(Disk.measure([[old]]) { true }[0].bytes == 0)
        #expect(abs((Disk.added(old) ?? 0) - now) < 60, "when it came is not when it was written")
        let volume = try #require(Disk.volume(of: tree.root))
        #expect(volume.total > volume.free && volume.free > 0)
    }

    @Test func whatMacOSNotesInAFolderIsNoSignThatSomebodyUsesIt() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("a/old.txt", daysOld: 300)
        for mark in [".DS_Store", ".com.apple.containermanagerd.metadata.plist"] {
            try tree.file("a/\(mark)")
            try tree.file("empty/\(mark)")
        }
        let now = Int(Date().timeIntervalSince1970), used = Disk.measure(tree.root.appending(path: "a")), empty = Disk.measure(tree.root.appending(path: "empty"))
        #expect((299...301).contains((now - (used.newest ?? now)) / 86_400) && used.bytes == 12 * 1024, "it takes its room all the same")
        #expect(empty.newest == nil && empty.bytes == 8 * 1024)
    }

    @Test func anAppIsAsOldHereAsWhatLiesInIt() throws {
        let tree = Tree()
        defer { tree.remove() }
        let app = tree.root.appending(path: "Maker.app"), now = Int(Date().timeIntervalSince1970)
        try tree.file("Maker.app/Contents/Info.plist")
        try tree.file("Odd.app/Info.plist")
        #expect(Disk.installed(app) == Disk.added(app.appending(path: "Contents")) && (now - 60...now + 60).contains(Disk.installed(app) ?? 0))
        let odd = tree.root.appending(path: "Odd.app")
        #expect(Disk.installed(odd) != nil && Disk.installed(odd) == Disk.added(odd) && Disk.installed(tree.root.appending(path: "None.app")) == nil)
    }

    @Test func sizesAndAgesReadTheWayOneSaysThem() {
        let sizes: [(Int64, String)] = [(-5, "0 KB"), (4096, "4 KB"), (999_400, "999 KB"), (999_600, "1 MB"), (3_500_000, "3.5 MB"), (25_140_000, "25 MB"), (999_700_000, "1 GB"),
                                        (12_430_000_000, "12.4 GB"), (99_960_000_000, "100 GB"), (194_650_000_000, "195 GB"), (999_600_000_000, "1 TB"), (1_250_000_000_000, "1.25 TB")]
        for (bytes, text) in sizes { #expect(Bytes.text(bytes) == text) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        // One in the morning: what was two hours ago was yesterday.
        let now = 1_800_000_000 / 86_400 * 86_400 + 3600
        #expect(Ago.text(now - 1800, now: now, calendar: calendar) == "today" && Ago.text(now - 7200, now: now, calendar: calendar) == "yesterday")
        #expect(Ago.text(now + 9000, now: now, calendar: calendar) == "today", "a clock that was put back makes nothing come from tomorrow")
        let ages = [2: "2 days ago", 13: "13 days ago", 14: "2 weeks ago", 60: "8 weeks ago", 61: "2 months ago", 200: "6 months ago", 729: "23 months ago", 730: "2 years ago", 1500: "4 years ago"]
        for (days, text) in ages { #expect(Ago.text(now - days * 86_400, now: now, calendar: calendar) == text) }
        #expect(LastUse.opened(now).text(now: now) == "Opened today" && LastUse.thrown(now).text(now: now) == "Thrown away today" && LastUse.changed(5).time == 5)
        #expect(LastUse.added(now - 3 * 86_400).text(now: now) == "Added 3 days ago" && LastUse.added(7).time == 7)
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

    @Test func whatLeavesTheDiskLeavesTheMapAndComesBackToItsPlace() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("movies/2024/trip.mov", kilobytes: 20_000)
        try tree.file("movies/2024/note.txt", kilobytes: 40)
        try tree.file("projects/app/big.o", kilobytes: 18_000)
        try tree.file(".Trash/old.bin", kilobytes: 2_000)
        let map = try #require(SpaceScan.look(at: tree.root)), whole = map.root.bytes, year = try #require(map.root.children[0].children.first)
        #expect(map.root.children.map(\.name) == ["movies", "projects", ".Trash"])
        // A large thing takes its line along; the folders above it get lighter and change places.
        let trip = SpaceScan.take("movies/2024/trip.mov", bytes: 0, from: map.root)
        #expect(trip.bytes == 20_000 * 1024 && year.children.isEmpty && year.bytes == 40 * 1024 && map.root.bytes == whole - trip.bytes)
        #expect(map.root.children.map(\.name) == ["projects", ".Trash", "movies"])
        SpaceScan.put(trip, into: ".Trash", of: map.root)
        #expect(map.root.bytes == whole && map.root.children.map(\.name) == [".Trash", "projects", "movies"] && map.root.children[0].children.map(\.name) == ["trip.mov"])
        SpaceScan.put(SpaceScan.take(".Trash/trip.mov", bytes: 0, from: map.root), into: "movies/2024", of: map.root)
        #expect(map.root.children.map(\.name) == ["movies", "projects", ".Trash"] && year.children.map(\.name) == ["trip.mov"] && year.bytes == 20_040 * 1024)
        // What is too small for a line only weighs, and so does what lies below a folder without one.
        SpaceScan.put(SpaceScan.take("movies/2024/note.txt", bytes: 40 * 1024, from: map.root), into: "small/folder", of: map.root)
        #expect(year.bytes == trip.bytes && map.root.children.count == 3 && map.root.bytes == whole)

        let jo = URL(fileURLWithPath: "/Users/jo"), film = jo.appending(path: "Movies/film.mov")
        #expect(SpaceScan.path(of: film, seenFrom: jo) == "Movies/film.mov" && SpaceScan.path(of: film, seenFrom: URL(fileURLWithPath: "/")) == "Users/jo/Movies/film.mov")
        #expect(SpaceScan.path(of: film, seenFrom: URL(fileURLWithPath: "/System/Volumes/Data")) == "Users/jo/Movies/film.mov" && SpaceScan.path(of: film, seenFrom: URL(fileURLWithPath: "/Users/joanna")) == nil)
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

struct ClutterTests {
    private func look(_ tree: Tree, now: Int = Int(Date().timeIntervalSince1970)) throws -> Clutter {
        try #require(Look.take(at: tree.root, passing: [], isHome: true, now: now)).clutter
    }

    @Test func theMapOfAHomeIsTheSameWhetherOrNotItIsLookedAtCloser() throws {
        let tree = Tree()
        defer { tree.remove() }
        // Enough folders for several threads to meet, and a file with a name in two of them.
        for index in 0..<120 { try tree.file("code/part\(index % 7)/deep\(index)/file.bin", kilobytes: 4 + index % 9) }
        let shared = try tree.file("code/shared.bin", kilobytes: 2_000)
        try FileManager.default.createDirectory(at: tree.root.appending(path: "other"), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: shared, to: tree.root.appending(path: "other/again.bin"))
        let whole = try tree.du()
        for _ in 0..<8 {
            let look = try #require(Look.take(at: tree.root, passing: [], isHome: true))
            #expect(look.map.root.bytes == whole && look.map.entries == 1 + 1 + 7 + 120 + 120 + 1 + 1, "the root, code, its parts, their folders and files, the shared one once, and other")
            #expect(look.clutter.alike.isEmpty, "a second name is no second file")
        }
        #expect(Look.take(at: tree.root, passing: [], isHome: true, isCancelled: { true }) == nil)
    }

    @Test func whatIsLargeOrAnInstallerIsFoundInTheUsersOwnFoldersOnly() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.large("Movies/film.mov", megabytes: 60)
        try tree.large("Movies/clip.mov", megabytes: 20)
        try tree.large("Downloads/Tool.DMG", megabytes: 70)
        try tree.file("Downloads/tiny.pkg", kilobytes: 40)
        // One thing although it is a folder, and folders an app keeps in order by itself.
        try tree.large("Movies/Trip.fcpbundle/clip.mov", megabytes: 55)
        try tree.large("Pictures/Photos Library.photoslibrary/originals/one.mov", megabytes: 60)
        try tree.large("Pictures/Photo Booth Library/Originals/two.mov", megabytes: 60)
        try tree.large("Music/Music/Media.localized/Music/three.m4a", megabytes: 60)
        // Not the user's own: the Library, hidden folders, and a tool that was installed.
        try tree.large("Library/Application Support/App/data.db", megabytes: 60)
        try tree.large(".cache/model.bin", megabytes: 60)
        try tree.file("miniforge/bin/python")
        try tree.large("miniforge/lib/libmath.dylib", megabytes: 60)
        // In a project under version control an image is part of the project.
        try tree.file("code/system/.git/HEAD")
        try tree.large("code/system/images/base.iso", megabytes: 60)
        let clutter = try look(tree)
        #expect(clutter.large.map { String($0.path.dropFirst(tree.root.path.count + 1)) }.sorted() == ["Movies/Trip.fcpbundle", "Movies/film.mov", "code/system/images/base.iso"])
        #expect(clutter.installers.map(\.path) == [tree.root.appending(path: "Downloads/Tool.DMG").path])
        #expect(clutter.alike.map { ($0.path as NSString).lastPathComponent }.sorted() == ["clip.mov", "film.mov"], "what lies in a repository or a package is no copy to clean up")
        #expect(clutter.large.first { $0.path.hasSuffix("film.mov") }?.bytes == Int64(60 * 1_048_576))
    }

    @Test func aProjectIsKnownByWhatLiesBesideItsDependencies() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("code/site/package.json", daysOld: 90)
        try tree.file("code/site/src/index.js", daysOld: 70)
        try tree.file("code/site/node_modules/left/index.js", kilobytes: 300)
        try tree.file("code/site/.next/cache/blob", kilobytes: 200)
        try tree.file("code/tool/Cargo.toml", daysOld: 200)
        try tree.file("code/tool/target/debug/tool", kilobytes: 500)
        // Nothing beside it says that a command brings these back.
        try tree.file("Documents/build/plan.pdf", kilobytes: 900)
        try tree.file("cli/lib/node_modules/tool/package.json")
        try tree.file("cli/lib/node_modules/tool/node_modules/dep/index.js", kilobytes: 900)
        // Files another store holds as well free next to nothing.
        try tree.file("code/linked/package.json")
        try tree.file("code/linked/node_modules/.pnpm/dep/index.js", kilobytes: 900)
        let projects = try look(tree).projects.sorted { $0.path < $1.path }, now = Int(Date().timeIntervalSince1970)
        #expect(projects.map { ($0.path as NSString).lastPathComponent } == ["site", "tool"])
        #expect(projects[0].parts.map(\.name) == ["node_modules", ".next"] && projects[0].parts.map(\.bytes) == [300 * 1024, 200 * 1024])
        // What counts is when somebody worked on it, not when its dependencies were fetched.
        #expect((69...71).contains((now - projects[0].newest) / 86_400) && (199...201).contains((now - projects[1].newest) / 86_400))
        // A file from the future says nothing about when.
        try tree.file("code/tool/odd.txt")
        try tree.date("code/tool/odd.txt", days: 9_000)
        #expect((now - (try look(tree).projects.first { $0.path.hasSuffix("tool") }?.newest ?? now)) / 86_400 >= 199)
    }
}

struct ProjectTests {
    private let now = Int(Date().timeIntervalSince1970)

    private func projects(_ tree: Tree) throws -> [String: Clutter.Project] {
        let found = try #require(Look.take(at: tree.root, passing: [], isHome: true)).clutter.projects
        return Dictionary(uniqueKeysWithValues: found.map { (String($0.path.dropFirst(tree.root.path.count + 1)), $0) })
    }

    @Test func aRepositoryRestsOnlyAsAWhole() throws {
        let tree = Tree()
        defer { tree.remove() }
        // Whoever works on one part of it may need the other at any time.
        try tree.file("code/shop/.git/HEAD")
        try tree.file("code/shop/packages/web/package.json", daysOld: 300)
        try tree.file("code/shop/packages/web/node_modules/dep/index.js", kilobytes: 900)
        try tree.file("code/shop/packages/api/main.swift", daysOld: 5)
        // What git itself writes is nobody's work.
        try tree.file("code/quiet/.git/FETCH_HEAD")
        try tree.file("code/quiet/package.json", daysOld: 200)
        try tree.file("code/quiet/node_modules/dep/index.js", kilobytes: 900)
        // Somebody keeps their settings in the home folder under version control: that makes no project of all they own.
        try tree.file(".git/HEAD")
        try tree.file(".zshrc")
        try tree.file("code/alone/package.json", daysOld: 100)
        try tree.file("code/alone/node_modules/dep/index.js", kilobytes: 900)

        let found = try projects(tree)
        func days(_ path: String) -> Int { (now - (found[path]?.newest ?? now)) / 86_400 }
        #expect(Set(found.keys) == ["code/shop/packages/web", "code/quiet", "code/alone"])
        #expect(found["code/shop/packages/web"]?.repository == tree.root.appending(path: "code/shop").path && (4...6).contains(days("code/shop/packages/web")))
        #expect(found["code/quiet"]?.repository == tree.root.appending(path: "code/quiet").path && (199...201).contains(days("code/quiet")))
        #expect(found["code/alone"]?.repository == nil && (99...101).contains(days("code/alone")))
    }

    @Test func aFolderCalledBuildIsXcodesOnlyWithATraceOfIt() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("code/lantern/Lantern.xcodeproj/project.pbxproj", daysOld: 200)
        try tree.file("code/lantern/build/XCBuildData/build.db")
        try tree.file("code/lantern/build/Release/app.o", kilobytes: 900)
        try tree.file("code/tower/Tower.xcworkspace/contents.xcworkspacedata", daysOld: 200)
        try tree.file("code/tower/DerivedData/Build/Intermediates.noindex/app.o", kilobytes: 700)
        // Somebody's own folder, and one with no project beside it.
        try tree.file("code/boat/Boat.xcodeproj/project.pbxproj")
        try tree.file("code/boat/build/plans.pdf", kilobytes: 900)
        try tree.file("Documents/house/build/XCBuildData/x", kilobytes: 900)
        let found = try projects(tree)
        #expect(Set(found.keys) == ["code/lantern", "code/tower"] && found["code/lantern"]?.parts.map(\.name) == ["build"] && found["code/tower"]?.parts.map(\.name) == ["DerivedData"])
    }
}

struct TwinTests {
    @Test func copiesAreFoundByContentAndTheOneToKeepComesFirst() throws {
        let tree = Tree()
        defer { tree.remove() }
        func write(_ path: String, _ seed: UInt8, changing at: Int? = nil) throws -> URL {
            let url = try tree.file(path)
            var data = Data(repeating: seed, count: 1_500_000)
            if let at { data[at] ^= 1 }
            try data.write(to: url)
            return url
        }
        let original = try write("Movies/film.mov", 1), copy = try write("Movies/2024/film copy.mov", 1)
        _ = try write("Downloads/film.mov", 1)
        // Same length, same beginning and end: only the middle tells them apart.
        _ = try write("Movies/other.mov", 1, changing: 700_000)
        _ = try write("Movies/alone.mov", 9)
        // A copy the Finder makes shares its data and takes no room of its own.
        try #require(clonefile(original.path, tree.root.appending(path: "Movies/clone.mov").path, 0) == 0)
        let clutter = try #require(Look.take(at: tree.root, passing: [], isHome: true)).clutter
        #expect(clutter.alike.count == 6)
        let groups = Twins.find(among: clutter.alike, home: tree.root.path)
        #expect(groups.count == 1 && groups[0].count == 3)
        #expect(groups[0].map { tree.short(URL(fileURLWithPath: $0.path)) }.last == "Downloads/film.mov", "what only passed through goes before what was put somewhere")
        #expect(groups[0][1].path == copy.path && groups[0][0].path.hasPrefix(tree.root.path + "/Movies/"))
        #expect(Twins.cloneMark(of: original.path) == Twins.cloneMark(of: tree.root.appending(path: "Movies/clone.mov").path) && Twins.cloneMark(of: copy.path) != Twins.cloneMark(of: original.path))
        #expect(Twins.find(among: clutter.alike, home: tree.root.path, isCancelled: { true }).isEmpty && Twins.find(among: [], home: "/").isEmpty)
        // A file that is gone by then is like no other.
        try FileManager.default.removeItem(at: copy)
        #expect(Twins.find(among: clutter.alike, home: tree.root.path).map(\.count) == [2])
        let pile = Pile(kind: .duplicates, items: groups[0].map { Junk(url: URL(fileURLWithPath: $0.path), bytes: $0.bytes, twin: 0) }, roots: [])
        #expect(pile.bytes == groups[0][0].bytes * 2, "one of three stays")
    }
}

struct CleanerTests {
    private let apps = [AppBundle(url: URL(fileURLWithPath: "/Applications/Shell Desk.app"), name: "Shell Desk", identifier: "com.shelldesk.app"),
                        AppBundle(url: URL(fileURLWithPath: "/Applications/Busy Browser.app"), name: "Busy Browser", identifier: "com.busy.Browser"),
                        AppBundle(url: URL(fileURLWithPath: "/Applications/Busy Mail.app"), name: "Busy Mail", identifier: "com.busy.Mail")]

    @Test func aLookFindsWhatComesBackByItselfAndLeavesTheRest() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("Library/Developer/Xcode/DerivedData/Lantern-abcdefghijklmnopqrstuvwxyzab/Build/app.o", kilobytes: 900)
        try tree.file("Library/Developer/Xcode/DerivedData/Lib-def/Index/store", kilobytes: 300)
        try tree.file("Library/Developer/Xcode/Archives/2026-03-01/Lantern.xcarchive/app", kilobytes: 1_500)
        try tree.file("Library/Caches/com.maker.app/data", kilobytes: 1_100)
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
        for day in 1...3 { try tree.file("Library/Logs/DiagnosticReports/Tool-\(day).ips", kilobytes: 100, daysOld: day * 10) }
        try tree.file("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", kilobytes: 3_000)
        try tree.file(".m2/repository/lib.jar", kilobytes: 1_200)
        try tree.file(".android/avd/Pixel_9.avd/userdata.img", kilobytes: 1_300)
        try tree.file(".android/avd/Pixel_9.ini")
        try tree.file(".cache/huggingface/hub/models--maker--small/blobs/a", kilobytes: 1_400)
        try tree.file("Documents/thesis.pdf", kilobytes: 5_000)

        let piles = Cleaner.look(home: tree.root), ids = ["caches", "logs", "xcode", "packages", "builds", "emulators", "models", "docker", "archives"]
        #expect(piles.map(\.id) == ids)
        func pile(_ id: String) throws -> Pile { try #require(piles.first { $0.id == id }) }
        // The system's caches stay, with Apple's prefix or without, and package managers have a line of their own.
        #expect(try pile("caches").items.map(\.title) == ["com.maker.app"])
        // A log folder counts as old only if nothing in it was written to lately; the system's
        // stay, and the reports of crashes are one line.
        #expect(try pile("logs").items.map(\.title) == ["Old App", "Crash reports"] && pile("logs").items[1].urls.count == 2 && pile("logs").items[1].bytes == 200 * 1024)
        #expect(try pile("xcode").items.map(\.title) == ["Lantern", "Lib-def"] && pile("xcode").bytes == 1_200 * 1024, "largest first, and without what only machines read")
        #expect(try pile("packages").items.map(\.title) == ["Homebrew", "npm"] && pile("packages").items[1].place == ".npm")
        #expect(try pile("builds").items[0].warning != nil && pile("builds").fate(of: pile("builds").items[0]) == .trashed)
        #expect(try pile("emulators").items.map(\.title) == ["Pixel 9"] && pile("emulators").items[0].urls.map(\.lastPathComponent) == ["Pixel_9.avd", "Pixel_9.ini"])
        #expect(try pile("models").items.map(\.title) == ["maker/small"] && pile("archives").items.map(\.title) == ["Lantern"])
        #expect(try pile("docker").kind.fate == .kept && pile("docker").bytes == 3_000 * 1024)
        // Removing is confined to the folders the things lie in.
        #expect(try pile("packages").roots.map(\.lastPathComponent).prefix(2) == ["Caches", "Caches"])
        #expect(try pile("xcode").roots.map(tree.short) == ["Library/Developer/Xcode/DerivedData"])
        for pile in piles { #expect(pile.items.flatMap(\.urls).allSatisfy { Remover.isAllowed($0, within: pile.roots, home: tree.root) }) }
        // What does not add up to a megabyte is not worth a line, and a crumb is not one in it.
        try FileManager.default.removeItem(at: tree.root.appending(path: "Library/Logs/Old App"))
        try tree.file("Library/Developer/Xcode/DerivedData/Crumb/file", kilobytes: 20)
        let again = Cleaner.look(home: tree.root)
        #expect(again.map(\.id) == ids.filter { $0 != "logs" } && again.first { $0.id == "xcode" }?.items.count == 2)
        #expect(Cleaner.look(home: tree.root.appending(path: "nobody")).isEmpty)
        #expect(Set(Cleaner.sources.map(\.kind.id)).count == Cleaner.sources.count)
    }

    @Test func whatToolsStillRunFromGoesToTheTrash() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file(".npm/_npx/0a1b/node_modules/tool/index.js", kilobytes: 1_100)
        try tree.file(".npm/_cacache/content/blob", kilobytes: 1_200)
        let packages = try #require(Cleaner.look(home: tree.root).first)
        #expect(packages.kind == .packages && packages.items.map(\.title) == ["npm", "npx"] && packages.items.map(packages.fate) == [.remade, .trashed])
        // Caches that were in use go from the same places once their app is closed.
        #expect(Cleaner.roots(of: .inUse, home: tree.root) == Cleaner.roots(of: .caches, home: tree.root) && !Cleaner.roots(of: .inUse, home: tree.root).isEmpty)
    }

    @Test func theCachesOfAnAppAreOneLineWithItsNameWhereverTheyLie() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("Library/Caches/com.shelldesk.app/data", kilobytes: 1_100)
        try tree.file("Library/Caches/com.shelldesk.app.ShipIt/update.zip", kilobytes: 700)
        // Built on Chromium: its caches lie in its data, next to what must stay.
        try tree.file("Library/Application Support/Shell Desk/Code Cache/js/a", kilobytes: 300)
        try tree.file("Library/Application Support/Shell Desk/GPUCache/b", kilobytes: 200)
        try tree.file("Library/Application Support/Shell Desk/settings.json", kilobytes: 500)
        try tree.file("Library/Application Support/BusySoft/Browser/Local State")
        try tree.file("Library/Application Support/BusySoft/Browser/Default/Code Cache/js/a", kilobytes: 600)
        try tree.file("Library/Application Support/BusySoft/Browser/Default/History", kilobytes: 600)
        // An app in a sandbox keeps the folder itself.
        try tree.file("Library/Containers/ch.paper.notes/Data/Library/Caches/pages/a", kilobytes: 900)
        try tree.file("Library/Containers/com.apple.Notes/Data/Library/Caches/pages/a", kilobytes: 900)
        // More than a cache: these say so, and each part of the maker's folder is a line.
        try tree.file("Library/Caches/com.spotify.client/Data/a", kilobytes: 2_000)
        try tree.file("Library/Caches/JetBrains/Idea2026.1/caches/a", kilobytes: 800)
        try tree.file("Library/Caches/JetBrains/Pit2026.1/caches/a", kilobytes: 750)

        let piles = Cleaner.look(home: tree.root, apps: apps), caches = try #require(piles.first)
        #expect(piles.map(\.id) == ["caches"])
        #expect(caches.items.map(\.title) == ["Shell Desk", "com.spotify.client", "ch.paper.notes", "Idea2026.1", "Pit2026.1", "Browser"])
        let desk = caches.items[0]
        #expect(desk.bytes == 2_300 * 1024 && desk.urls.map(tree.short).sorted() == [
            "Library/Application Support/Shell Desk/Code Cache", "Library/Application Support/Shell Desk/GPUCache", "Library/Caches/com.shelldesk.app", "Library/Caches/com.shelldesk.app.ShipIt",
        ])
        #expect(desk.owner == .app(apps[0]) && desk.warning == nil && caches.fate(of: desk) == .remade)
        #expect(caches.items[2].urls.map(tree.short) == ["Library/Containers/ch.paper.notes/Data/Library/Caches/pages"] && caches.items[2].owner == .folder("ch.paper.notes"))
        #expect(caches.items.filter { $0.warning != nil }.map(\.title) == ["com.spotify.client", "Idea2026.1", "Pit2026.1"] && caches.fate(of: caches.items[1]) == .trashed)
        #expect(tree.short(caches.items[5].urls[0]) == "Library/Application Support/BusySoft/Browser/Default/Code Cache")

        // What is open keeps its caches. An app is open under its own identifier only; for a
        // folder nobody knows the app of, the name has to do.
        let open = Cleaner.look(home: tree.root, apps: apps, running: Running([("com.shelldesk.app", "Shell Desk"), ("com.busy.Mail", "Busy Mail")]))
        #expect(open.map(\.id) == ["caches", "in-use"] && open[1].items.map(\.title) == ["Shell Desk", "Browser"] && open[1].kind.fate == .kept)
        let running = Running([("com.busy.Mail", "Busy Mail"), ("com.busy.Browser.helper", "X")])
        #expect(running.uses(.app(apps[2])) && running.uses(.app(apps[1])) && !running.uses(.app(apps[0])))
        #expect(!running.uses(.app(AppBundle(url: apps[0].url, name: "Busy Mailer", identifier: "com.busy.Mailer"))), "an identifier that merely begins the same is another app's")
        #expect(running.uses(.folder("BusySoft")) && running.uses(.folder("com.busy.mail.agent")) && !running.uses(.folder("Xylophone")), "a name of a letter or two says nothing")
        #expect(!Running().uses(.folder("anything")))
        #expect(Running.isPart("com.busy.Mail", of: "com.busy.mail") && Running.isPart("com.busy.mail.helper", of: "com.busy.Mail") && !Running.isPart("com.busy.mailer", of: "com.busy.mail"))
        // A maker's folder is the app's if it is the only one of that maker, but an identifier speaks for itself.
        #expect(Cleaner.app(of: "BusySoft", among: apps) == nil && Cleaner.app(of: "BusySoft", among: Array(apps.prefix(2)))?.name == "Busy Browser")
        #expect(Cleaner.app(of: "com.busy.Other", among: Array(apps.prefix(2))) == nil && Cleaner.app(of: "BusySoft/Busy-Browser", among: apps)?.name == "Busy Browser")
    }
}

struct OrphanTests {
    @Test func onlyWhatCarriesTheIdentifierOfAnAppThatIsGoneIsAnOrphan() throws {
        let tree = Tree()
        defer { tree.remove() }
        for path in ["Application Support/com.gone.lantern/data", "Preferences/com.gone.lantern.plist", "Caches/com.gone.lantern.helper/a", "Saved Application State/com.gone.lantern.savedState/w",
                     "Group Containers/AB12CD34EF.com.gone.lantern/shared", "Application Support/lantern/profile.db", "HTTPStorages/org.other.desktop/a",
                     // Apple's own, no identifier, an app that is there, one of the same maker, one macOS knows from elsewhere.
                     "Preferences/com.apple.finder.plist", "Application Support/Paper Notes/data", "Preferences/notes.v2.old", "Preferences/ch.paper.notes.plist", "Caches/ch.paper.other/a",
                     "Preferences/com.elsewhere.tool.plist", "Preferences/com.service.agent.plist"] {
            try tree.file("Library/\(path)", daysOld: 40)
        }
        // Somebody writes to it: whatever it is, it is not gone.
        try tree.file("Library/Application Support/io.alive.daemon/state")
        try tree.file("System/LaunchDaemons/com.service.daemon.plist")
        let library = tree.root.appending(path: "Library"), system = tree.root.appending(path: "System")
        let orphans = Orphans.find(in: library, system: system, present: ["ch.paper.notes"], isKnown: { $0 == "com.elsewhere.tool" })
        #expect(orphans.map(\.identifier) == ["com.gone.lantern", "org.other.desktop"] && orphans.map(\.name) == ["lantern", "other"])
        #expect(orphans[0].urls.map(tree.short).sorted() == [
            "Library/Application Support/com.gone.lantern", "Library/Application Support/lantern", "Library/Caches/com.gone.lantern.helper",
            "Library/Group Containers/AB12CD34EF.com.gone.lantern", "Library/Preferences/com.gone.lantern.plist", "Library/Saved Application State/com.gone.lantern.savedState",
        ])
        // A folder that only bears the name stays, if an app that is there could be meant by it.
        let near = Orphans.find(in: library, system: system, present: ["ch.paper.notes", "net.magic.lantern"], isKnown: { _ in false })
        #expect(near.first?.urls.contains { $0.lastPathComponent == "lantern" } == false && near.map(\.identifier).contains("com.elsewhere.tool"))
        #expect(Orphans.identifier(in: "AB12CD34EF.group.com.maker.app.plist") == "com.maker.app" && Orphans.identifier(in: "group.com.maker.app") == "com.maker.app")
        #expect(["com.maker", "com.apple.mail", "group.com.apple.notes", "file.name.with.dots", "com..app", "Some App 2.0.1"].allSatisfy { Orphans.identifier(in: $0) == nil })
        #expect(Orphans.name(of: "com.maker.app") == "maker" && Orphans.name(of: "com.maker.Paint.helper") == "Paint" && Orphans.name(of: "com.maker.mac.2") == "maker")
        // A number some tool made up is no name: the whole identifier says more.
        #expect(Orphans.name(of: "com.maker.d4c31b2a90") == "com.maker.d4c31b2a90" && Orphans.name(of: "com.maker.paint3d") == "paint3d")
    }
}

struct ScanTests {
    private func bundle(_ tree: Tree, _ name: String, _ identifier: String) throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleName": name], format: .xml, options: 0)
        try plist.write(to: tree.file("Applications/\(name).app/Contents/Info.plist"))
    }

    private func scan(_ tree: Tree, days: Int, running: Running = Running(), lastOpened: @escaping @Sendable (URL) -> Int? = Disk.lastOpened,
                      isCancelled: @escaping @Sendable () -> Bool = { false }) -> (piles: [String: Pile], order: [Shelf], map: SpaceMap?) {
        let home = tree.root.appending(path: "home"), news = OSAllocatedUnfairLock(initialState: [Scan.News]())
        let subject = Scan.Subject(home: home, appFolders: [tree.root.appending(path: "Applications")], system: tree.root.appending(path: "System"), running: running, isKnown: { _ in false },
                                   lastOpened: lastOpened)
        Scan.run(subject, now: Int(Date().timeIntervalSince1970) + days * 86_400, isCancelled: isCancelled) { one in news.withLock { $0.append(one) } }
        var piles: [String: Pile] = [:], order: [Shelf] = [], map: SpaceMap?
        for one in news.withLock({ $0 }) {
            switch one {
            case .found(let shelf, let found):
                order.append(shelf)
                for pile in found {
                    #expect(pile.kind.shelf == shelf && piles[pile.id] == nil)
                    piles[pile.id] = pile
                }
            case .mapped(let one): map = one
            case .progress: break
            }
        }
        return (piles, order, map)
    }

    @Test func everythingIsOfferedOnceAndInTheRightPlace() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("home/Library/Caches/com.maker.app/data", kilobytes: 1_100)
        try tree.large("home/Movies/film.mov", megabytes: 60)
        try tree.large("home/Movies/recent.mov", megabytes: 70)
        try tree.date("home/Movies/recent.mov", days: 390)
        // The same content twice: one copy, and not also a large file.
        try tree.large("home/Movies/twice.mov", megabytes: 80)
        try tree.large("home/Documents/twice.mov", megabytes: 80)
        try tree.large("home/Downloads/Tool.dmg", megabytes: 90)
        // An old download goes as a whole, with whatever lies in it.
        try tree.large("home/Downloads/footage/one.mov", megabytes: 100)
        try tree.large("home/Downloads/footage/Player.pkg", megabytes: 10)
        try tree.file("home/Downloads/fresh.zip", kilobytes: 2_000)
        try tree.date("home/Downloads/fresh.zip", days: 390)
        try tree.file("home/code/site/package.json")
        try tree.file("home/code/site/node_modules/dep/index.js", kilobytes: 3_000)
        try tree.file("home/code/busy/package.json")
        try tree.date("home/code/busy/package.json", days: 380)
        try tree.file("home/code/busy/node_modules/dep/index.js", kilobytes: 3_000)
        try tree.file("home/.Trash/old.zip", kilobytes: 4_000)
        try tree.file("home/Library/Application Support/MobileSync/Backup/0001/blob", kilobytes: 2_500)
        try PropertyListSerialization.data(fromPropertyList: ["Device Name": "Ada's phone", "Product Name": "iPhone 17"], format: .xml, options: 0)
            .write(to: tree.root.appending(path: "home/Library/Application Support/MobileSync/Backup/0001/Info.plist"))
        try tree.file("home/Library/Application Support/com.gone.lantern/data", kilobytes: 1_300)
        try bundle(tree, "Shell Desk", "com.shelldesk.app")

        let (piles, order, map) = scan(tree, days: 400)
        #expect(Set(order) == Set(Shelf.allCases) && order.count == 7, "each shelf is told once, also when there is nothing on it")
        func titles(_ id: String) -> [String]? { piles[id]?.items.map(\.title) }
        #expect(titles("caches") == ["com.maker.app"] && titles("projects") == ["site"] && piles["projects"]?.items.map(\.place) == ["node_modules"])
        #expect(titles("installers") == ["Tool.dmg"] && titles("downloads") == ["footage"])
        #expect(titles("old") == ["film.mov"] && titles("large") == ["recent.mov"])
        #expect(titles("duplicates") == ["twice.mov", "twice.mov"] && piles["duplicates"]?.bytes == Int64(80 * 1_048_576) && Set(piles["duplicates"]?.items.map(\.twin) ?? []) == [0])
        #expect(titles("trash") == ["old.zip"] && titles("backups") == ["Ada's phone"] && piles["backups"]?.items.first?.place == "iPhone 17")
        #expect(titles("orphans") == ["lantern"], "the caches of an app that is gone are offered as caches, and not once more")
        // Spotlight remembers nothing about the apps of this test: nobody claims that one is not used.
        #expect(piles["unused"] == nil)
        #expect(map?.root.bytes == (try tree.du("home")))
        // Whatever is offered may be removed from where it lies, and nothing else.
        for pile in piles.values { #expect(pile.items.flatMap(\.urls).allSatisfy { Remover.isAllowed($0, within: pile.roots, home: tree.root.appending(path: "home")) }) }

        // On the first day nothing is old yet, and a scan that is called off says nothing.
        let fresh = scan(tree, days: 0).piles
        #expect(fresh["projects"] == nil && fresh["old"] == nil && fresh["downloads"] == nil && fresh["orphans"] == nil && fresh["large"]?.items.count == 3)
        let off = scan(tree, days: 0, isCancelled: { true })
        #expect(off.order.isEmpty && off.map == nil)
    }
}

extension ScanTests {
    @Test func anAppCountsAsUnusedOnlyIfNothingSaysOtherwise() throws {
        let tree = Tree(), day = 86_400, now = Int(Date().timeIntervalSince1970) + 400 * day
        let locked = tree.root.appending(path: "Applications/Locked.app")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            tree.remove()
        }
        for name in ["Rested", "Daily", "Writer", "Cacher", "Open", "Never", "Locked"] {
            try bundle(tree, name, "com.\(name.lowercased()).app")
            try tree.file("Applications/\(name).app/Contents/MacOS/\(name)", kilobytes: 1_200)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        try tree.file("home/Library/Application Support/Rested/data.db", kilobytes: 300, daysOld: 200)
        try tree.file("home/Library/Caches/com.rested.app/blob", kilobytes: 1_500, daysOld: 200)
        // These two wrote something ten days ago, whatever Spotlight remembers.
        try tree.file("home/Library/Application Support/Writer/data.db", kilobytes: 300)
        try tree.date("home/Library/Application Support/Writer/data.db", days: 390)
        try tree.file("home/Library/Caches/com.cacher.app/blob", kilobytes: 1_500)
        try tree.date("home/Library/Caches/com.cacher.app/blob", days: 390)
        let opened: @Sendable (URL) -> Int? = { ["Daily.app": now - 3 * day, "Never.app": nil][$0.lastPathComponent, default: now - 200 * day] }

        let piles = scan(tree, days: 400, running: Running([("com.open.app", "Open")]), lastOpened: opened).piles, unused = try #require(piles["unused"])
        #expect(Set(unused.items.map(\.title)) == ["Rested", "Never"])
        // One that is not this user's to remove is shown, and never offered to be ticked.
        #expect(piles["others"]?.items.map(\.title) == ["Locked"] && piles["others"]?.kind.fate == .kept)
        let rested = try #require(unused.items.first { $0.title == "Rested" }), never = try #require(unused.items.first { $0.title == "Never" })
        // It goes with what it left. Its caches are offered as caches already, and not once more.
        #expect(rested.urls.map(tree.short) == ["Applications/Rested.app", "home/Library/Application Support/Rested"] && rested.isApp && rested.place.hasSuffix("/Applications"))
        #expect(rested.last == .opened(now - 200 * day))
        if case .added(let time) = never.last { #expect((399...401).contains((now - time) / day)) } else { Issue.record("nobody opened it, so nobody may say so") }
        // One that came a hundred days ago was not opened yet, which is no reason to let it go.
        let early = scan(tree, days: 100) { ["Rested.app": now - 500 * day][$0.lastPathComponent] }.piles["unused"]
        #expect(early?.items.map(\.title) == ["Rested"])
    }

    @Test func aProjectGoesByTheNameOfItsRepository() throws {
        let tree = Tree()
        defer { tree.remove() }
        try tree.file("home/code/shop/.git/HEAD")
        try tree.file("home/code/shop/packages/web/package.json")
        try tree.file("home/code/shop/packages/web/node_modules/dep/index.js", kilobytes: 1_200)
        try tree.file("home/code/site/package.json")
        try tree.file("home/code/site/node_modules/dep/index.js", kilobytes: 1_100)
        let projects = try #require(scan(tree, days: 90).piles["projects"])
        #expect(projects.items.map(\.title) == ["shop", "site"] && projects.items.map(\.place) == ["packages/web/node_modules", "node_modules"])
        #expect(projects.items.map(projects.fate) == [.trashed, .trashed] && tree.short(projects.items[0].url) == "home/code/shop/packages/web/node_modules")
        #expect(scan(tree, days: 50).piles["projects"] == nil, "two months are not over")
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

    @Test func whatSomebodyInstalledIsListedAndWhatBelongsToMacOSIsNot() throws {
        let tree = Tree(), files = FileManager.default
        defer { tree.remove() }
        let folder = tree.root.appending(path: "Applications"), maker = try app(tree, "Maker", "com.maker.app")
        _ = try app(tree, "alpha", "org.alpha.tool")
        // One by Apple can go like any other. A link into the system, as Safari is one, cannot.
        _ = try app(tree, "Notes", "com.apple.Notes")
        try tree.file("System/Browser.app/Contents/Info.plist")
        try files.createSymbolicLink(at: folder.appending(path: "Browser.app"), withDestinationURL: tree.root.appending(path: "System/Browser.app"))
        // A maker may put its apps into a folder of its own. What lies deeper is a part of something.
        _ = try app(tree, "Suite/Draw", "com.suite.draw")
        _ = try app(tree, "Suite/Extras/Setup", "com.suite.setup")
        try tree.file("Applications/readme.txt")
        let apps = Leftovers.apps(in: [folder, tree.root.appending(path: "missing")])
        #expect(apps.map(\.name) == ["alpha", "Draw", "Maker", "Notes"] && apps[2].identifier == maker.identifier && apps[2].version == "2.1")
        #expect(Leftovers.apps(in: [folder], except: "org.alpha.tool").map(\.name) == ["Draw", "Maker", "Notes"], "the app that asks is not on its own list")
        for name in ["Notes.app", "Suite", "Browser.app"] { try files.removeItem(at: folder.appending(path: name)) }

        // A bundle whose name is there but empty is called by its file.
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.blank.app", "CFBundleDisplayName": "", "CFBundleName": " "], format: .xml, options: 0)
        try FileManager.default.createDirectory(at: tree.root.appending(path: "Applications/Blank Sheet.app/Contents"), withIntermediateDirectories: true)
        try plist.write(to: tree.root.appending(path: "Applications/Blank Sheet.app/Contents/Info.plist"))
        #expect(Leftovers.apps(in: [folder]).map(\.name) == ["alpha", "Blank Sheet", "Maker"] && apps[2].url.lastPathComponent == "Maker.app")

        // The name is the one the Finder shows. The others an app goes by may be what its folders are called.
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "net.lamp.desk", "CFBundleDisplayName": "Lamp Desktop", "CFBundleName": "bluelamp"], format: .xml, options: 0)
            .write(to: tree.file("Applications/Blue Lamp.app/Contents/Info.plist"))
        let lamp = try #require(Leftovers.apps(in: [folder]).first { $0.identifier == "net.lamp.desk" })
        #expect(lamp.name == "Blue Lamp" && lamp.aliases == ["Lamp Desktop", "bluelamp"])
        try tree.file("Library/Application Support/bluelamp/data.db")
        try tree.file("Library/Preferences/bluelamp.plist")
        let library = tree.root.appending(path: "Library"), found = Leftovers.find(for: lamp, among: [lamp, maker], library: library, system: tree.root.appending(path: "System"))
        #expect(found.map { tree.short($0.url) } == ["Library/Application Support/bluelamp"], "a name counts for folders only")
        #expect(Cleaner.app(of: "bluelamp", among: [maker, lamp]) == lamp)
    }

    @Test func anAppThatCameOrWentIsNoticedAndOneOfTheWholeMacIsTold() throws {
        let tree = Tree(), files = FileManager.default
        defer { tree.remove() }
        let folder = tree.root.appending(path: "Applications"), maker = try app(tree, "Maker", "com.maker.app"), draw = try app(tree, "Suite/Draw", "com.suite.draw")
        let stamp = Leftovers.stamp(of: [folder])
        #expect(stamp.count == 2 && Leftovers.stamp(of: [folder]) == stamp)
        try files.removeItem(at: draw.url)
        let without = Leftovers.stamp(of: [folder])
        #expect(without != stamp)
        _ = try app(tree, "Lantern", "com.lantern.app")
        #expect(Leftovers.stamp(of: [folder]) != without && Leftovers.stamp(of: [tree.root.appending(path: "missing")]) == [0])

        // Without the right to write, only the Finder removes it: to the app itself, or to the folder it lies in.
        #expect(Leftovers.isOurs(maker.url))
        for path in [maker.url.path, folder.path] {
            try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
            #expect(!Leftovers.isOurs(maker.url))
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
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
        // "Browser" in "Busy" is Busy Browser's; "Drive" next to it is not.
        let busy = AppBundle(url: URL(fileURLWithPath: "/Applications/Busy Browser.app"), name: "Busy Browser", identifier: "com.busy.Browser")
        #expect(Leftovers.isMaker("Busy", of: busy) && Leftovers.isPart("Browser", of: busy, in: "Busy") && !Leftovers.isPart("Drive", of: busy, in: "Busy"))
        #expect(!Leftovers.isMaker("Elsewhere", of: maker) && !Leftovers.isMaker("Common", of: AppBundle(url: busy.url, name: "X", identifier: "com.x.app")))
        // The word that names the app is not the maker's: the folder of another browser is not Busy's.
        #expect(Leftovers.isMaker("BusySoftware", of: busy) && !Leftovers.isMaker("OtherBrowser-Data", of: busy) && Leftovers.isPart("Busy-Browser", of: busy, in: "BusySoftware"))
        #expect(!Leftovers.isMaker("Maker", of: AppBundle(url: busy.url, name: "Maker", identifier: "maker.app")), "two words name no maker")
        #expect(!Leftovers.isMaker("Apple", of: AppBundle(url: busy.url, name: "Notes", identifier: "com.apple.Notes")), "what is called after Apple belongs to macOS")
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
        let result = Remover.remove([cache, link, keep, sibling, tree.root.appending(path: "Caches/missing")], way: .forGood, within: roots)
        #expect(result.stayed.map(\.lastPathComponent) == ["thesis.pdf", "other"] && result.moved.isEmpty, "what is gone already did not stay")
        #expect(!FileManager.default.fileExists(atPath: cache.path) && FileManager.default.fileExists(atPath: keep.path) && FileManager.default.fileExists(atPath: sibling.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil && FileManager.default.fileExists(atPath: roots[0].path))
    }

    @Test func theFoldersEveryHomeHasStayWhateverAScanMayClaim() {
        let home = URL(fileURLWithPath: "/Users/jo")
        for path in ["", "Documents", "Downloads", "Library", "Library/Caches", "Library/Preferences", "Library/Application Support", "Pictures", ".Trash", "Documents/../Desktop"] {
            #expect(!Remover.isAllowed(home.appending(path: path), within: [URL(fileURLWithPath: "/Users"), home], home: home), "\(path)")
        }
        for path in ["Documents/thesis.pdf", "Library/Caches/com.maker.app", "code", "Downloads/Library"] {
            #expect(Remover.isAllowed(home.appending(path: path), within: [home], home: home), "\(path)")
        }
    }

    @Test func aMapOffersOnlyWhatIsTheUsersAndWhole() {
        let home = URL(fileURLWithPath: "/Users/jo"), apps = [URL(fileURLWithPath: "/Applications")]
        for path in ["/Users/jo/Movies/trip.mov", "/Users/jo/code/app", "/Users/jo/Library/Application Support/Maker", "/Applications/Maker.app", "/Users/jo/Pictures/Old.photoslibrary"] {
            #expect(Remover.isOffered(URL(fileURLWithPath: path), home: home, appFolders: apps), "\(path)")
        }
        for path in ["/Users/jo", "/Users/jo/Movies", "/Users/jo/Library/Mail", "/Users/jo/Library/Containers/com.apple.Notes", "/Users/jo/Library/Group Containers/group.com.apple.notes",
                     "/Users/jo/.Trash/old.bin", "/Applications", "/Applications/Maker.app/Contents", "/Users/jo/Pictures/Old.photoslibrary/originals", "/Users/ann/Movies/trip.mov",
                     "/Library/Updates", "/System", "/private/var"] {
            #expect(!Remover.isOffered(URL(fileURLWithPath: path), home: home, appFolders: apps), "\(path)")
        }
    }

    @Test func whatWentToTheTrashComesBackUnlessSomethingTookItsPlace() throws {
        let tree = Tree()
        defer { tree.remove() }
        let binned = try tree.file("Trash/film.mov", kilobytes: 8), taken = try tree.file("Trash/notes.txt"), gone = tree.root.appending(path: "Trash/gone.txt")
        try tree.file("Documents/notes.txt", kilobytes: 12)
        let moved = [Remover.Moved(from: tree.root.appending(path: "Movies/2024/film.mov"), to: binned), .init(from: tree.root.appending(path: "Documents/notes.txt"), to: taken),
                     .init(from: tree.root.appending(path: "Documents/gone.txt"), to: gone)]
        #expect(Remover.putBack(moved) == [moved[1], moved[2]])
        #expect(Disk.size(of: moved[0].from) == 8 * 1024 && !FileManager.default.fileExists(atPath: binned.path), "with the folder it lay in, if that is gone too")
        #expect(Disk.size(of: moved[1].from) == 12 * 1024 && FileManager.default.fileExists(atPath: taken.path), "nothing is overwritten")
        #expect(Remover.isTrash(URL(fileURLWithPath: "/Users/jo/.Trash")) && Remover.isTrash(URL(fileURLWithPath: "/Volumes/Disk/.Trashes/501")) && !Remover.isTrash(URL(fileURLWithPath: "/Users/jo")))
    }
}
