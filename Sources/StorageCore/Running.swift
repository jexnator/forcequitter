import Foundation

/// Whom something on the disk belongs to, to tell whether it is in use.
public enum Owner: Equatable, Sendable {
    /// An installed app.
    case app(AppBundle)
    /// No app is known by it: the name of its folder has to tell.
    case folder(String)
}

/// The apps that are open.
public struct Running: Equatable, Sendable {
    /// In small letters.
    let identifiers: Set<String>
    /// The first word of each name, which is how makers call their folders. A word of three
    /// letters or less would fit to anything.
    private let words: Set<String>

    public init(_ apps: [(identifier: String, name: String)] = []) {
        identifiers = Set(apps.map { $0.identifier.lowercased() })
        words = Set(apps.compactMap { app in app.name.split(separator: " ").first.map { Leftovers.plain(String($0)) } }.filter { $0.count >= 4 })
    }

    /// Whether an identifier is that of an app itself, or of a helper of it.
    public static func isPart(_ identifier: String, of app: String) -> Bool {
        let identifier = identifier.lowercased(), app = app.lowercased()
        return identifier == app || identifier.hasPrefix(app + ".")
    }

    /// Whether somebody is using what belongs to an owner: the app itself, a helper of it, or
    /// for a folder nobody knows the app of, an app whose identifier or name it bears.
    public func uses(_ owner: Owner) -> Bool {
        switch owner {
        case .app(let bundle):
            return identifiers.contains { Self.isPart($0, of: bundle.identifier) }
        case .folder(let name):
            let folder = name.lowercased(), plain = Leftovers.plain(name)
            return identifiers.contains(where: folder.contains) || words.contains(where: plain.contains)
        }
    }
}
