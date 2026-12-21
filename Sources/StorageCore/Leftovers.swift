import Foundation

/// An app that can be uninstalled.
public struct AppBundle: Identifiable, Equatable, Sendable {
    public let url: URL
    public let name: String
    public let identifier: String
    public let version: String

    public var id: String { url.path }

    public init(url: URL, name: String, identifier: String, version: String = "") {
        self.url = url
        self.name = name
        self.identifier = identifier
        self.version = version
    }
}

/// Something an app left outside of its bundle.
public struct Leftover: Identifiable, Equatable, Sendable {
    public let url: URL
    /// The folder of the Library it lies in, e.g. "Application Support".
    public let place: String
    public var bytes: Int64
    /// It lies in the Library of the whole Mac: removing it takes the user's password in the Finder.
    public let isSystemWide: Bool

    public var id: String { url.path }

    public init(url: URL, place: String, bytes: Int64 = 0, isSystemWide: Bool = false) {
        self.url = url
        self.place = place
        self.bytes = bytes
        self.isSystemWide = isSystemWide
    }
}

/// Finds the apps on this Mac and what each one left in the Library.
public enum Leftovers {
    /// Places in a Library where apps keep things, and whether a folder named after the app
    /// counts there. Everywhere else only the app's identifier does.
    private static let places: [(folder: String, byName: Bool)] = [
        ("Application Support", true), ("Caches", true), ("Logs", true), ("Preferences", false), ("Preferences/ByHost", false), ("Containers", false),
        ("Group Containers", false), ("Saved Application State", false), ("LaunchAgents", false), ("HTTPStorages", false), ("WebKit", false),
        ("Application Scripts", false), ("Cookies", false),
    ]
    private static let systemPlaces = ["LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools", "Application Support"]

    /// The apps in a set of folders, by name. Apple's own are left out: they belong to macOS.
    /// So is the app that asks, which cannot remove itself while it runs.
    public static func apps(in folders: [URL], except own: String? = Bundle.main.bundleIdentifier) -> [AppBundle] {
        folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []).compactMap { url -> AppBundle? in
                guard url.pathExtension == "app", let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier, !identifier.hasPrefix("com.apple."),
                      identifier != own else { return nil }
                let info = bundle.infoDictionary ?? [:]
                // Some bundles carry a name that is empty: the next one counts then, at last the file's.
                let names = [info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String, url.deletingPathExtension().lastPathComponent]
                let name = names.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? identifier
                return AppBundle(url: url, name: name, identifier: identifier, version: info["CFBundleShortVersionString"] as? String ?? "")
            }
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Whether an entry of a Library belongs to an identifier: it is called exactly that, or
    /// that with something after a dot (a settings file, a helper), or it is a group that ends in it.
    static func isOwned(_ entry: String, by identifier: String) -> Bool {
        let entry = entry.lowercased(), identifier = identifier.lowercased()
        let words = identifier.split(separator: ".", omittingEmptySubsequences: false)
        // A single word is no identifier: "com" would own half the Library.
        guard words.count >= 2, !words.contains(where: \.isEmpty) else { return false }
        if entry == identifier { return true }
        // Two words name a maker as much as an app: only the thing itself counts then, with
        // what kind of file it is, never what merely begins the same.
        guard words.count >= 3 else { return entry.hasPrefix(identifier + ".") && !entry.dropFirst(identifier.count + 1).contains(".") }
        return entry.hasPrefix(identifier + ".") || entry.hasSuffix("." + identifier)
    }

    /// What an app left behind, without sizes. Nothing is claimed that another installed app
    /// has the better right to: `com.maker.app` does not take what is `com.maker.app.pro`'s.
    /// - Parameters:
    ///   - others: Every installed app, to tell their things apart.
    ///   - library: The user's Library.
    ///   - system: The Library of the whole Mac.
    public static func find(for app: AppBundle, among others: [AppBundle], library: URL, system: URL = URL(fileURLWithPath: "/Library")) -> [Leftover] {
        let rivals = others.filter { $0.identifier.lowercased() != app.identifier.lowercased() }
        func isMine(_ entry: String, byName: Bool) -> Bool {
            if isOwned(entry, by: app.identifier) {
                // Another app whose longer identifier fits as well has the better right.
                return !rivals.contains { $0.identifier.count > app.identifier.count && isOwned(entry, by: $0.identifier) }
            }
            return byName && entry.lowercased() == app.name.lowercased() && !rivals.contains { $0.name.lowercased() == app.name.lowercased() }
        }
        func look(in root: URL, _ folder: String, byName: Bool, isSystemWide: Bool) -> [Leftover] {
            let entries = (try? FileManager.default.contentsOfDirectory(at: root.appending(path: folder), includingPropertiesForKeys: nil, options: [])) ?? []
            return entries.filter { isMine($0.lastPathComponent, byName: byName) }.map { Leftover(url: $0, place: folder, isSystemWide: isSystemWide) }
        }
        let own = places.flatMap { look(in: library, $0.folder, byName: $0.byName, isSystemWide: false) }
        // Makers keep several apps in one folder of their own ("Google/Chrome"): the part that
        // is this app's goes, the maker's folder stays.
        let shared = ["Application Support", "Caches"].flatMap { place -> [Leftover] in
            let folders = (try? FileManager.default.contentsOfDirectory(at: library.appending(path: place), includingPropertiesForKeys: nil, options: [])) ?? []
            return folders.filter { folder in !own.contains { $0.url == folder } && isMaker(folder.lastPathComponent, of: app) }.flatMap { folder -> [Leftover] in
                let parts = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])) ?? []
                return parts.filter { isPart($0.lastPathComponent, of: app, in: folder.lastPathComponent) || isMine($0.lastPathComponent, byName: false) }
                    .map { Leftover(url: $0, place: place + "/" + folder.lastPathComponent, isSystemWide: false) }
            }
        }
        // In the Library of the whole Mac a name is not enough: only the identifier counts there.
        return own + shared + systemPlaces.flatMap { look(in: system, $0, byName: false, isSystemWide: true) }
    }

    /// The name launchd knows a job under, read from the file that describes it. Nil for what
    /// is no such file.
    public static func label(of job: URL) -> String? {
        guard job.pathExtension == "plist", let data = try? Data(contentsOf: job),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["Label"] as? String
    }

    /// Letters and digits only, in small letters: "Brave-Browser" and "Brave Browser" are the same.
    static func plain(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    /// Whether a folder is the maker's: its name holds the word of the app's identifier that
    /// says who made it, which is the second one ("com.google.Chrome"). The last word names the
    /// app and says nothing about the maker: "Browser" would make every browser's folder Brave's.
    static func isMaker(_ folder: String, of app: AppBundle) -> Bool {
        let words = app.identifier.split(separator: ".")
        guard words.count >= 3 else { return false }
        let maker = plain(String(words[1]))
        return maker.count >= 3 && plain(folder).contains(maker)
    }

    /// Whether a folder inside the maker's is this app's: it is called like the app, or like
    /// the app without the maker's name in front ("Chrome" in "Google" for "Google Chrome").
    static func isPart(_ entry: String, of app: AppBundle, in maker: String) -> Bool {
        let name = plain(app.name), entry = plain(entry), maker = plain(maker)
        guard !entry.isEmpty else { return false }
        return entry == name || (name.hasPrefix(maker) && name.dropFirst(maker.count) == entry)
    }
}
