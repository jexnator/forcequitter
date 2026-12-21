import Foundation

/// Takes things off the disk, and only where it was told it may.
public enum Remover {
    public enum Way: String, Codable, Sendable {
        /// Into the Trash, from where it can be brought back.
        case trash
        /// Gone at once; the room is free right away.
        case forGood
    }

    /// Whether something may be removed: it lies strictly below one of the folders that were
    /// named, however its path is spelled. A folder that was named is never removed itself.
    static func isAllowed(_ url: URL, within roots: [URL]) -> Bool {
        let path = url.standardizedFileURL.path
        return roots.contains { root in
            let folder = root.standardizedFileURL.path
            return folder.count > 1 && path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/") && path.count > folder.count + 1
        }
    }

    /// Removes files and folders. A link is removed as a link, never what it points to.
    /// - Parameter roots: The only folders anything is removed from.
    /// - Returns: What could not be removed: refused because it lies outside, or held by macOS.
    @discardableResult
    public static func remove(_ urls: [URL], way: Way, within roots: [URL]) -> [URL] {
        urls.filter { url in
            guard isAllowed(url, within: roots) else { return true }
            do {
                switch way {
                case .trash: try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                case .forGood: try FileManager.default.removeItem(at: url)
                }
                return false
            } catch {
                return true
            }
        }
    }
}
