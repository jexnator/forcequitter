import Foundation
import os

/// What of the user's own may not be needed any more, met on the way through the home folder.
struct Clutter: Sendable {
    /// A file, or a folder that counts as one thing.
    struct File: Equatable, Sendable {
        let path: String
        /// The room it takes on the disk.
        let bytes: Int64
        /// How much it holds.
        let length: Int64
        let modified: Int
    }

    /// Dependencies or build data of a project: a command brings them back.
    struct Part: Equatable, Sendable {
        let name: String
        let bytes: Int64
    }

    struct Project: Equatable, Sendable {
        let path: String
        /// The folder under version control it is, or is part of.
        let repository: String?
        /// When any file of its own was last written to, or of the repository's, in seconds since 1970.
        let newest: Int
        let parts: [Part]
    }

    var large: [File] = []
    var installers: [File] = []
    /// Files worth a comparison with others of the same length.
    var alike: [File] = []
    var projects: [Project] = []

    static let largeFloor: Int64 = 50_000_000
    static let alikeFloor: Int64 = 1_000_000

    /// What lies directly in the home folder and is not for this look: it has places of its own.
    static let elsewhere: Set<String> = ["Library", "Applications"]
    /// Folders that are one thing to their owner, also where no app is there to say so.
    static let wholes: Set<String> = ["app", "band", "fcpbundle", "imovielibrary", "logicx", "pvm", "rtfd", "sparsebundle", "utm", "vmwarevm", "xcarchive"]
    /// Folders an app keeps in order by itself: taking a file out would break them.
    static let managed: Set<String> = ["aplibrary", "lrdata", "lrlibrary", "musiclibrary", "photolibrary", "photoslibrary", "tvlibrary", "xcodeproj", "xcworkspace"]
    /// The same, for those that bear no ending: Photo Booth's, and the media of Music and TV.
    static let managedNames: Set<String> = ["Photo Booth Library", "Media.localized", "iTunes Media"]
    static let installerKinds: Set<String> = ["dmg", "ipsw", "iso", "mpkg", "pkg", "xip"]
    /// Folders a command makes again, and what has to lie beside them for that to be true.
    static let parts: [String: Set<String>] = [
        "node_modules": ["package.json"], ".next": ["package.json"], ".nuxt": ["package.json"], ".turbo": ["package.json"], ".svelte-kit": ["package.json"],
        ".angular": ["package.json"], ".parcel-cache": ["package.json"], "Pods": ["Podfile"], ".build": ["Package.swift"], "target": ["Cargo.toml", "pom.xml"],
        "build": ["build.gradle", "build.gradle.kts", "pubspec.yaml"], ".gradle": ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"],
        ".dart_tool": ["pubspec.yaml"], ".terraform": [".terraform.lock.hcl"],
        "venv": ["requirements.txt", "pyproject.toml", "Pipfile"], ".venv": ["requirements.txt", "pyproject.toml", "Pipfile"],
    ]
    static let markers = parts.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    /// Folders Xcode builds into if a project tells it to. People keep things of their own under
    /// such names as well, so one counts only with something in it that Xcode alone makes.
    static let xcodeParts: Set<String> = ["build", "DerivedData"]
    private static let xcodeTraces = ["XCBuildData", "Build/Intermediates.noindex", "Intermediates.noindex", "ModuleCache.noindex"]

    static func isXcodeProject(_ names: Set<String>) -> Bool {
        names.contains { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }
    }

    static func isXcodeBuild(_ path: String) -> Bool {
        xcodeTraces.contains { access(path + "/" + $0, F_OK) == 0 }
    }
    /// Folders full of what a package manager put there. Without the project they belong to
    /// beside them they are part of a tool somebody uses.
    static let machinery: Set<String> = ["node_modules", "site-packages", "Pods"]

    /// Whether a folder holds a tool that was installed there, such as a whole Python or a package
    /// manager: taking a file out would break it.
    static func isInstallation(_ names: Set<String>) -> Bool {
        names.contains("bin") && !names.isDisjoint(with: ["lib", "libexec", "pkg"]) && !names.contains(".git") && names.isDisjoint(with: markers)
    }
}

/// How far a look is.
public struct Headway: Equatable, Sendable {
    /// Files and folders seen so far.
    public let entries: Int
    /// The room they take.
    public let bytes: Int64
    /// Where the look is, such as "Library/Caches".
    public let place: String

    public init(entries: Int, bytes: Int64, place: String) {
        self.entries = entries
        self.bytes = bytes
        self.place = place
    }
}

/// One look at everything below a folder: where the room went, and in a home folder also what
/// of the user's own is large, or worth a comparison, or belongs to a project.
final class Look: @unchecked Sendable {
    private enum Role {
        /// Counted, and nothing more: the Library, hidden folders, what an app keeps in order.
        case counted
        /// The user's own, where every file is looked at closer.
        case own
        /// One thing although it is a folder.
        case whole
        /// Dependencies or build data of the project it lies in.
        case part
    }

    /// A folder while it is looked at.
    private final class Folder {
        let node: Node
        let path: String
        let role: Role
        let level: Int
        /// The first steps of the way to it.
        let place: String
        /// The folder under version control it lies in, or is. Copies in there are there for a reason.
        var repository: String?
        /// When anything of its own in it was last written to.
        var newest = 0
        /// The room of files that have no second name elsewhere: what is freed without it for sure.
        var alone: Int64 = 0
        /// Its files are shared with a store elsewhere: without it, next to nothing is freed.
        var isShared = false
        var parts: [Clutter.Part] = []

        init(node: Node, path: String, role: Role, level: Int, place: String, repository: String? = nil) {
            self.node = node
            self.path = path
            self.role = role
            self.level = level
            self.place = place
            self.repository = repository
        }
    }

    private struct Tally {
        var entries = 1
        var bytes: Int64 = 0
        var links: Set<UInt64> = []
        var shut: [String] = []
        var clouds: [String] = []
        var clutter = Clutter()
        /// When anything in a folder under version control was last written to, by its path.
        var repositories: [String: Int] = [:]
        var lastTold = ContinuousClock.now
    }

    private let location: URL
    private let clouds: Set<String>
    /// Seconds since 1970. What claims to be from later knows no time.
    private let now: Int
    private let progress: @Sendable (Headway) -> Void
    private let tally = OSAllocatedUnfairLock(uncheckedState: Tally())

    private init(_ location: URL, _ clouds: [String], _ now: Int, _ progress: @escaping @Sendable (Headway) -> Void) {
        self.location = location
        self.clouds = Set(clouds)
        self.now = now
        self.progress = progress
    }

    /// - Parameters:
    ///   - clouds: Folders of cloud services to stay out of, spelled with the location in front.
    ///   - isHome: The location is somebody's home folder: what is theirs is looked at closer.
    /// - Returns: Nil if there is nothing there, or the look was called off.
    static func take(at location: URL, passing clouds: [String], isHome: Bool, now: Int = Int(Date().timeIntervalSince1970),
                     progress: @escaping @Sendable (Headway) -> Void = { _ in }, isCancelled: @escaping @Sendable () -> Bool = { false }) -> (map: SpaceMap, clutter: Clutter)? {
        var status = stat()
        guard lstat(location.path, &status) == 0 else { return nil }
        let isFolder = status.st_mode & S_IFMT == S_IFDIR
        let node = Node(name: location.lastPathComponent, isFolder: isFolder, bytes: isFolder ? 0 : Int64(status.st_blocks) * 512)
        guard isFolder else { return (SpaceMap(root: node, location: location, entries: 1), Clutter()) }
        let look = Look(location, clouds, now, progress)
        let root = Folder(node: node, path: location.path, role: isHome ? .own : .counted, level: 0, place: "")
        guard Crawl<Folder>.run(at: location, value: root, visitor: .init(read: look.read, close: look.close), isCancelled: isCancelled) else { return nil }
        return look.tally.withLockUnchecked { tally in
            // Whoever works on one part of a repository may need the others at any time.
            tally.clutter.projects = tally.clutter.projects.map { project in
                .init(path: project.path, repository: project.repository, newest: max(project.newest, project.repository.flatMap { tally.repositories[$0] } ?? 0), parts: project.parts)
            }
            return (SpaceMap(root: node, location: location, entries: tally.entries, shut: Array(tally.shut.sorted().prefix(40)), clouds: tally.clouds.sorted()), tally.clutter)
        }
    }

    private func read(_ stop: Crawl<Folder>.Stop, _ entries: [Entry], _ bytes: Int64, _ isShut: Bool) -> [(name: String, value: Folder)] {
        let folder = stop.value, node = folder.node, names = folder.role == .own ? Set(entries.lazy.map(\.name)) : []
        let isOwn = folder.role == .own && !Clutter.isInstallation(names), markers = names.intersection(Clutter.markers)
        node.bytes += bytes
        node.isShut = isShut
        // Somebody who keeps their settings under version control did not mean everything they own.
        if folder.level > 0, names.contains(".git") { folder.repository = folder.path }
        if folder.role == .part { folder.isShared = entries.contains { $0.name == ".pnpm" } }
        var folders: [(name: String, value: Folder)] = [], seen = 0, passed: [String] = [], found = Clutter()
        // Which of several names of a file comes first is for all threads to agree on.
        let linked = entries.filter { !$0.isFolder && $0.links > 1 }.map(\.number)
        let fresh = linked.isEmpty ? [] : tally.withLockUnchecked { tally in Set(linked.filter { tally.links.insert($0).inserted }) }
        var taken = Set<UInt64>()
        for entry in entries {
            if entry.isFolder {
                seen += 1
                let path = folder.path == "/" ? "/" + entry.name : folder.path + "/" + entry.name
                // What a cloud never brought here takes no room and gets no line.
                guard !entry.isAway else {
                    node.bytes += entry.bytes
                    continue
                }
                // A cloud folder that is stayed out of gets one: it explains what the sum lacks.
                guard !clouds.contains(path) else {
                    node.bytes += entry.bytes
                    node.children.append(Node(name: entry.name, isFolder: true, bytes: entry.bytes, isCloud: true))
                    passed.append(relative(path))
                    continue
                }
                let place = folder.level == 0 ? entry.name : folder.level == 1 && folder.place == "Library" ? "Library/" + entry.name : folder.place
                folders.append((entry.name, Folder(node: Node(name: entry.name, isFolder: true), path: path, role: isOwn ? role(of: entry.name, at: path, in: folder, names, markers) : .counted,
                                                   level: folder.level + 1, place: place, repository: folder.repository)))
            } else {
                if entry.links > 1 {
                    guard fresh.contains(entry.number), taken.insert(entry.number).inserted else { continue }
                } else {
                    folder.alone += entry.bytes
                }
                seen += 1
                node.bytes += entry.bytes
                if entry.modified <= now { folder.newest = max(folder.newest, entry.modified) }
                if entry.bytes >= SpaceScan.fileFloor { node.children.append(Node(name: entry.name, isFolder: false, bytes: entry.bytes)) }
                if isOwn, entry.bytes >= Clutter.alikeFloor, !entry.isAway { sort(entry, in: folder, into: &found) }
            }
        }
        report(seen, node.bytes, folder, isShut, passed, found)
        return folders
    }

    /// Where a file of the user's belongs. An installer is an installer, whatever else it is.
    private func sort(_ entry: Entry, in folder: Folder, into found: inout Clutter) {
        let file = Clutter.File(path: folder.path + "/" + entry.name, bytes: entry.bytes, length: entry.length, modified: entry.modified)
        if folder.repository == nil, Clutter.installerKinds.contains((entry.name as NSString).pathExtension.lowercased()) { return found.installers.append(file) }
        if entry.bytes >= Clutter.largeFloor { found.large.append(file) }
        // A second name is not a second file, and takes no room.
        if folder.repository == nil, entry.links == 1 { found.alike.append(file) }
    }

    /// What a folder in one of the user's own is to them.
    /// - Parameters:
    ///   - names: What lies beside it.
    ///   - markers: Those of them that tell a project.
    private func role(of name: String, at path: String, in folder: Folder, _ names: Set<String>, _ markers: Set<String>) -> Role {
        if !markers.isEmpty, let needed = Clutter.parts[name], !needed.isDisjoint(with: markers) { return .part }
        if Clutter.xcodeParts.contains(name), Clutter.isXcodeProject(names), Clutter.isXcodeBuild(path) { return .part }
        if name.hasPrefix(".") || Clutter.machinery.contains(name) || Clutter.managedNames.contains(name) || folder.level == 0 && Clutter.elsewhere.contains(name) { return .counted }
        guard name.contains(".") else { return .own }
        let kind = (name as NSString).pathExtension.lowercased()
        if Clutter.managed.contains(kind) { return .counted }
        // A document that is a folder inside, such as a presentation, is one thing as well.
        let isPackage = Clutter.wholes.contains(kind) || (try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
        return isPackage ? .whole : .own
    }

    /// Everything below a folder was looked at. One thread at a time gets here.
    private func close(_ folder: Folder, _ parent: Folder?) {
        let node = folder.node
        node.children.sort { ($1.bytes, $0.name) < ($0.bytes, $1.name) }
        node.holdsShut = node.children.contains { $0.isShut || $0.isCloud || $0.holdsShut }
        if folder.role == .whole, node.bytes >= Clutter.largeFloor {
            let file = Clutter.File(path: folder.path, bytes: node.bytes, length: node.bytes, modified: folder.newest)
            tally.withLockUnchecked { $0.clutter.large.append(file) }
        }
        if !folder.parts.isEmpty {
            let project = Clutter.Project(path: folder.path, repository: folder.repository, newest: folder.newest, parts: folder.parts.sorted { $0.bytes > $1.bytes })
            tally.withLockUnchecked { $0.clutter.projects.append(project) }
        }
        if folder.role == .own, folder.repository == folder.path { tally.withLockUnchecked { $0.repositories[folder.path] = folder.newest } }
        guard let parent else { return }
        parent.node.bytes += node.bytes
        parent.alone += folder.alone
        // A folder macOS kept shut stays in the list whatever its size, and so does the way to
        // it: it is what explains a gap.
        if node.bytes >= SpaceScan.folderFloor || node.isShut || node.holdsShut { parent.node.children.append(node) }
        if folder.role == .part, !folder.isShared { parent.parts.append(Clutter.Part(name: node.name, bytes: folder.alone)) }
        // Dependencies that were fetched yesterday do not make a project a busy one.
        if parent.role != .own || folder.role == .own || folder.role == .whole { parent.newest = max(parent.newest, folder.newest) }
    }

    private func report(_ seen: Int, _ bytes: Int64, _ folder: Folder, _ isShut: Bool, _ passed: [String], _ found: Clutter) {
        let now = ContinuousClock.now
        let news = tally.withLockUnchecked { tally -> Headway? in
            tally.entries += seen
            tally.bytes += bytes
            if isShut, folder.level > 0 { tally.shut.append(relative(folder.path)) }
            tally.clouds += passed
            tally.clutter.large += found.large
            tally.clutter.installers += found.installers
            tally.clutter.alike += found.alike
            // Ten times a second is as often as anybody can read it.
            guard now - tally.lastTold >= .milliseconds(100) else { return nil }
            tally.lastTold = now
            return Headway(entries: tally.entries, bytes: tally.bytes, place: folder.place)
        }
        if let news { progress(news) }
    }

    private func relative(_ path: String) -> String {
        String(path.dropFirst(location.path == "/" ? 1 : location.path.count + 1))
    }
}
