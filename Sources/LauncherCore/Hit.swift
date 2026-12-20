import Foundation

/// Something on this Mac that can be opened.
public struct Hit: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable {
        case app, folder, file
    }

    public let path: String
    /// The name as Finder shows it.
    public let name: String
    public let kind: Kind

    public var id: String { path }

    public init(path: String, name: String, kind: Kind) {
        self.path = path
        self.name = name
        self.kind = kind
    }
}

/// The apps in the folders macOS keeps them in. A plain look into a handful of directories, so
/// that starting an app works even on a Mac where Spotlight is switched off.
public enum Applications {
    private static let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                                  "/System/Library/CoreServices/Applications", NSHomeDirectory() + "/Applications"]

    public static func installed() -> [Hit] {
        let manager = FileManager.default
        let apps = folders.flatMap { folder in
            ((try? manager.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.map { folder + "/" + $0 }
        } + ["/System/Library/CoreServices/Finder.app"]
        return apps.map { path in
            // The display name is localised and, for apps, comes without the extension.
            var name = manager.displayName(atPath: path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            return Hit(path: path, name: name, kind: .app)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
