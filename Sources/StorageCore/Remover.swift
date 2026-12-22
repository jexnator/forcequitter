import Foundation

/// Takes things off the disk, and only where it was told it may.
public enum Remover {
    public enum Way: String, Codable, Sendable {
        /// Into the Trash, from where it can be put back.
        case trash
        /// Gone at once; the room is free right away.
        case forGood
    }

    /// Something that lies in the Trash now, and where it came from.
    public struct Moved: Equatable, Sendable {
        public let from: URL
        public let to: URL

        public init(from: URL, to: URL) {
            self.from = from
            self.to = to
        }
    }

    public struct Result: Equatable, Sendable {
        /// What could not be removed: refused because it lies outside, or held by macOS.
        public var stayed: [URL]
        public var moved: [Moved]

        public init(stayed: [URL] = [], moved: [Moved] = []) {
            self.stayed = stayed
            self.moved = moved
        }
    }

    /// The folders every home has. They are never removed, whatever a scan may claim to have
    /// found, and neither is anything right in the Library: macOS and every app count on those.
    private static let standing: Set<String> = ["", "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", ".Trash"]

    /// Whether something may be removed: it lies strictly below one of the folders that were
    /// named, however its path is spelled. A folder that was named is never removed itself, and
    /// neither is one that every home has.
    public static func isAllowed(_ url: URL, within roots: [URL], home: URL? = nil) -> Bool {
        // Worked out from the spelling alone: whether something is there says nothing about where it lies.
        let path = url.standardized.path
        if let home = home?.standardized.path {
            guard path != home else { return false }
            if path.hasPrefix(home + "/"), standing.contains(String(path.dropFirst(home.count + 1))) || (path as NSString).deletingLastPathComponent == home + "/Library" { return false }
        }
        return roots.contains { root in
            let folder = root.standardized.path
            return folder.count > 1 && path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/") && path.count > folder.count + 1
        }
    }

    /// Whether something a map of the disk shows may be offered to be thrown away. Not what
    /// belongs to macOS or to somebody else, not a folder every home has, and not the inside of
    /// something that is one thing to its owner, such as an app or a photo library.
    public static func isOffered(_ url: URL, home: URL, appFolders: [URL]) -> Bool {
        let names = url.standardized.pathComponents, insides = names.dropLast().map { ($0 as NSString).pathExtension.lowercased() }
        return isAllowed(url, within: [home] + appFolders, home: home) && !names.contains(".Trash") && !names.contains { $0.lowercased().contains("com.apple.") }
            && Clutter.managed.union(Clutter.wholes).isDisjoint(with: insides)
    }

    /// Removes files and folders. A link is removed as a link, never what it points to.
    /// - Parameters:
    ///   - roots: The only folders anything is removed from.
    ///   - home: The home folder, whose own folders stay in any case.
    @discardableResult
    public static func remove(_ urls: [URL], way: Way, within roots: [URL], home: URL? = nil) -> Result {
        var result = Result()
        for url in urls {
            guard isAllowed(url, within: roots, home: home) else {
                result.stayed.append(url)
                continue
            }
            do {
                switch way {
                case .trash:
                    var place: NSURL?
                    try FileManager.default.trashItem(at: url, resultingItemURL: &place)
                    if let place = place as URL? { result.moved.append(Moved(from: url, to: place)) }
                case .forGood: try FileManager.default.removeItem(at: url)
                }
            } catch {
                // Gone in the meantime is as good as removed.
                if (error as? CocoaError)?.code != .fileNoSuchFile { result.stayed.append(url) }
            }
        }
        return result
    }

    /// Puts things from the Trash back to where they were.
    /// - Returns: What stayed in the Trash: something new has taken its place, or it was emptied.
    @discardableResult
    public static func putBack(_ moved: [Moved]) -> [Moved] {
        moved.filter { thing in
            do {
                try FileManager.default.createDirectory(at: thing.from.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: thing.to, to: thing.from)
                return false
            } catch {
                return true
            }
        }
    }

    /// Whether a folder is a Trash: the user's, or the one of another volume.
    public static func isTrash(_ folder: URL) -> Bool {
        folder.lastPathComponent == ".Trash" || folder.deletingLastPathComponent().lastPathComponent == ".Trashes"
    }
}
