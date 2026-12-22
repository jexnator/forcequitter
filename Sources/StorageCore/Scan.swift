import Darwin
import Foundation
import os

/// One look at everything on this Mac that could go. Nothing is changed.
public enum Scan {
    /// What is looked at, and what is known about it already.
    public struct Subject: Sendable {
        public let home: URL
        public let appFolders: [URL]
        /// The Library of the whole Mac.
        public let system: URL
        public let running: Running
        /// Folders of cloud services to stay out of.
        public let clouds: [String]
        /// Whether macOS knows an app by an identifier, wherever it lies.
        public let isKnown: @Sendable (String) -> Bool
        /// When a file or an app was last opened, in seconds since 1970.
        public let lastOpened: @Sendable (URL) -> Int?

        /// - Parameter countsClouds: What cloud services keep on this Mac counts for the map. It is never offered.
        public init(home: URL, appFolders: [URL], system: URL, running: Running, countsClouds: Bool = false, isKnown: @escaping @Sendable (String) -> Bool,
                    lastOpened: @escaping @Sendable (URL) -> Int? = Disk.lastOpened) {
            self.home = Disk.real(home)
            self.appFolders = appFolders
            self.system = system
            self.running = running
            clouds = countsClouds ? [] : SpaceScan.clouds(of: self.home, seenFrom: self.home)
            self.isKnown = isKnown
            self.lastOpened = lastOpened
        }

        var library: URL { home.appending(path: "Library") }
    }

    public enum News: Sendable {
        case progress(Headway)
        /// All there is for a shelf. It is final.
        case found(Shelf, [Pile])
        /// Where the room in the home folder went, which the same look finds out.
        case mapped(SpaceMap)
    }

    /// Something rests for that long: an app and a download for half a year, a large file for a year.
    static let appRest = 182 * 86_400, downloadRest = 182 * 86_400, fileRest = 365 * 86_400
    /// Nobody worked on a project for two months.
    static let projectRest = 60 * 86_400

    /// Looks at the known places and at the apps on one thread while others go through the home
    /// folder, and tells what it finds as soon as a shelf is complete.
    /// - Parameters:
    ///   - now: Seconds since 1970, for what counts as old.
    ///   - tell: Called from several threads.
    public static func run(_ subject: Subject, now: Int = Int(Date().timeIntervalSince1970), isCancelled: @escaping @Sendable () -> Bool = { false },
                           tell: @escaping @Sendable (News) -> Void) {
        let scan = Run(subject: subject, now: now, isCancelled: isCancelled)
        let tell: @Sendable (News) -> Void = { news in if !isCancelled() { tell(news) } }
        let known = OSAllocatedUnfairLock(initialState: [Pile]()), group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            let apps = Leftovers.apps(in: subject.appFolders)
            let piles = Cleaner.look(home: subject.home, apps: apps, running: subject.running, now: now, isCancelled: isCancelled)
            known.withLock { $0 = piles.filter { $0.kind.shelf == .developer } }
            let junk = piles.filter { $0.kind.shelf == .junk }, offered = Set(junk.flatMap { $0.items.flatMap(\.urls) }.map(\.path))
            tell(.found(.junk, junk))
            tell(.found(.trash, scan.trash()))
            let unused = scan.unused(among: apps, besides: offered)
            tell(.found(.apps, unused.filter { $0.kind == .unused } + scan.orphans(without: apps, besides: offered) + unused.filter { $0.kind == .others }))
        }
        if let (map, clutter) = Look.take(at: subject.home, passing: subject.clouds, isHome: true, now: now,
                                          progress: { tell(.progress($0)) }, isCancelled: isCancelled) {
            tell(.mapped(map))
            // Each thing is offered once, or the sum would promise room that is not there: what
            // lies in an old download goes with it, and a copy is a copy before it is a large file.
            let downloads = scan.downloads(), folders = downloads.map { $0.path + "/" }
            func own(_ files: [Clutter.File]) -> [Clutter.File] { files.filter { file in !folders.contains(where: file.path.hasPrefix) } }
            let installers = own(clutter.installers), copies = scan.duplicates(among: own(clutter.alike))
            tell(.found(.installers, scan.piles(.installers, installers)))
            tell(.found(.duplicates, copies))
            let taken = Set(installers.map(\.path) + copies.flatMap { $0.items.map(\.id) }), passing = downloads.filter { !taken.contains($0.path) }
            let rest = taken.union(passing.map(\.path))
            tell(.found(.files, scan.piles(.downloads, passing) + scan.large(own(clutter.large).filter { !rest.contains($0.path) }) + scan.backups()))
            group.wait()
            // What comes back by itself first, then what weighs most.
            tell(.found(.developer, (known.withLock { $0 } + scan.idle(clutter.projects)).sorted {
                ($0.kind.fate == .remade ? 0 : $0.kind.fate == .kept ? 2 : 1, $1.bytes) < ($1.kind.fate == .remade ? 0 : $1.kind.fate == .kept ? 2 : 1, $0.bytes)
            }))
        }
        group.wait()
    }
}

/// One kind each: turns what was met on the way into piles.
private struct Run: Sendable {
    let subject: Scan.Subject
    let now: Int
    let isCancelled: @Sendable () -> Bool

    /// The folder something lies in, from the home folder on.
    private func place(of url: URL) -> String {
        let folder = url.deletingLastPathComponent().path, home = subject.home.path
        return folder == home ? "Home folder" : folder.hasPrefix(home + "/") ? String(folder.dropFirst(home.count + 1)) : folder
    }

    /// When a file was last of use: opened, as Spotlight remembers it, or else changed or brought to where it is.
    private func lastUse(of file: Clutter.File) -> LastUse {
        let url = URL(fileURLWithPath: file.path)
        if let opened = subject.lastOpened(url) { return .opened(opened) }
        let added = Disk.added(url) ?? 0
        return added > file.modified ? .added(added) : .changed(file.modified)
    }

    private func junk(_ file: Clutter.File, _ last: LastUse? = nil, twin: Int? = nil) -> Junk {
        let url = URL(fileURLWithPath: file.path)
        return Junk(url: url, place: place(of: url), bytes: file.bytes, last: last ?? lastUse(of: file), twin: twin)
    }

    func piles(_ kind: Kind, _ files: [Clutter.File]) -> [Pile] {
        [Cleaner.pile(kind, files.map { junk($0) }, roots: [subject.home])].compactMap { $0 }
    }

    /// What came to Downloads long ago and was not opened since, each folder as one thing.
    func downloads() -> [Clutter.File] {
        let entries = Cleaner.entries(of: subject.home.appending(path: "Downloads")).filter { !$0.lastPathComponent.hasPrefix(".") }.filter { entry in
            now - max(Disk.added(entry) ?? now, subject.lastOpened(entry) ?? 0) >= Scan.downloadRest
        }
        return zip(entries, Disk.measure(entries.map { [$0] }, isCancelled: isCancelled)).compactMap { entry, size in
            // Somebody still works in a folder that was written to lately.
            size.newest.flatMap { now - $0 >= Scan.downloadRest ? Clutter.File(path: entry.path, bytes: size.bytes, length: size.bytes, modified: $0) : nil }
        }
    }

    /// Large files, apart by whether anybody used them within the year.
    func large(_ files: [Clutter.File]) -> [Pile] {
        let items = files.map { junk($0) }
        return [(Kind.old, items.filter { now - ($0.last?.time ?? now) >= Scan.fileRest }), (.large, items.filter { now - ($0.last?.time ?? now) < Scan.fileRest })]
            .compactMap { Cleaner.pile($0.0, $0.1, roots: [subject.home]) }
    }

    /// Copies stay beside each other, those that waste most first.
    func duplicates(among files: [Clutter.File]) -> [Pile] {
        let items = Twins.find(among: files, home: subject.home.path, isCancelled: isCancelled).enumerated().flatMap { mark, copies in copies.map { junk($0, twin: mark) } }
        let pile = Pile(kind: .duplicates, items: items, roots: [subject.home])
        return pile.bytes >= Cleaner.floor ? [pile] : []
    }

    /// What projects nobody works on can have again. One that is part of a repository goes by the
    /// name of that: "web" says little, "shop" with the way to its "packages/web" says it all.
    func idle(_ projects: [Clutter.Project]) -> [Pile] {
        let parts = projects.filter { $0.newest > 0 && now - $0.newest >= Scan.projectRest }.flatMap { project in
            let root = project.repository ?? project.path
            return project.parts.filter { $0.bytes >= Cleaner.floor }.map { part in
                let path = project.path + "/" + part.name
                return Junk(url: URL(fileURLWithPath: path), title: (root as NSString).lastPathComponent, place: String(path.dropFirst(root.count + 1)), bytes: part.bytes, last: .changed(project.newest))
            }
        }
        return [Cleaner.pile(.projects, parts, roots: [subject.home])].compactMap { $0 }
    }

    func trash() -> [Pile] {
        let trash = subject.home.appending(path: ".Trash"), entries = Cleaner.entries(of: trash).filter { $0.lastPathComponent != ".DS_Store" }
        let items = zip(entries, Disk.measure(entries.map { [$0] }, isCancelled: isCancelled)).map { entry, size in
            Junk(url: entry, bytes: size.bytes, last: Disk.added(entry).map(LastUse.thrown))
        }
        return [Cleaner.pile(.trash, items, roots: [trash])].compactMap { $0 }
    }

    /// Apps nobody opened for long, each with what it left in the user's Library. One that runs
    /// is in use, whatever Spotlight remembers, and so is one that wrote something lately: not
    /// every start gets around to Spotlight. Those that belong to the whole Mac are a pile of
    /// their own, which only the Finder can clear.
    /// - Parameter offered: Paths that are offered already, such as the app's caches.
    func unused(among apps: [AppBundle], besides offered: Set<String>) -> [Pile] {
        let opened = apps.map { subject.lastOpened($0.url) }
        // Spotlight remembers nothing at all: then nobody knows what is not used.
        guard opened.contains(where: { $0 != nil }) else { return [] }
        let idle = zip(apps, opened).compactMap { app, opened -> (app: AppBundle, last: LastUse, left: [URL], caches: [URL])? in
            // An app that only just came was not opened yet, which is no reason to let it go.
            let last = opened.map(LastUse.opened) ?? .added(Disk.installed(app.url) ?? now)
            guard now - last.time >= Scan.appRest, !subject.running.uses(.app(app)) else { return nil }
            let left = Leftovers.find(for: app, among: apps, library: subject.library, system: subject.system).filter { !$0.isSystemWide }.map(\.url)
            return (app, last, left.filter { !offered.contains($0.path) }, left.filter { offered.contains($0.path) })
        }
        let sizes = Disk.measure(idle.flatMap { [[$0.app.url], $0.left, $0.caches] }, isCancelled: isCancelled)
        let items = idle.enumerated().compactMap { index, entry -> Junk? in
            let bundle = sizes[index * 3], left = sizes[index * 3 + 1], caches = sizes[index * 3 + 2]
            guard now - max(left.newest ?? 0, caches.newest ?? 0) >= Scan.appRest else { return nil }
            return Junk(url: entry.app.url, urls: [entry.app.url] + entry.left, title: entry.app.name, place: place(of: entry.app.url), bytes: bundle.bytes + left.bytes, last: entry.last,
                        owner: .app(entry.app))
        }
        return [Kind.unused, .others].compactMap { kind in
            Cleaner.pile(kind, items.filter { Leftovers.isOurs($0.url) == (kind == .unused) }, roots: subject.appFolders + [subject.library])
        }
    }

    func orphans(without apps: [AppBundle], besides offered: Set<String>) -> [Pile] {
        let orphans = Orphans.find(in: subject.library, system: subject.system, present: apps.map(\.identifier) + subject.running.identifiers, isKnown: subject.isKnown, now: now)
            .map { (orphan: $0, urls: $0.urls.filter { !offered.contains($0.path) }) }.filter { !$0.urls.isEmpty }
        let items = zip(orphans, Disk.measure(orphans.map(\.urls), isCancelled: isCancelled)).map { entry, size in
            Junk(url: entry.urls[0], urls: entry.urls, title: entry.orphan.name, place: entry.orphan.identifier, bytes: size.bytes, last: size.newest.map(LastUse.changed))
        }
        return [Cleaner.pile(.orphans, items, roots: [subject.library])].compactMap { $0 }
    }

    /// Backups the Finder made of iPhones and iPads, under the name of the device.
    func backups() -> [Pile] {
        let folder = subject.library.appending(path: "Application Support/MobileSync/Backup"), entries = Cleaner.entries(of: folder).filter { !$0.lastPathComponent.hasPrefix(".") }
        let items = zip(entries, Disk.measure(entries.map { [$0] }, isCancelled: isCancelled)).map { entry, size in
            let info = NSDictionary(contentsOf: entry.appending(path: "Info.plist")) as? [String: Any]
            return Junk(url: entry, title: info?["Device Name"] as? String, place: info?["Product Name"] as? String ?? "Backup", bytes: size.bytes,
                        last: ((info?["Last Backup Date"] as? Date).map { Int($0.timeIntervalSince1970) } ?? size.newest).map(LastUse.changed))
        }
        return [Cleaner.pile(.backups, items, roots: [folder])].compactMap { $0 }
    }
}
