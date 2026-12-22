import Foundation

/// Finds what apps left in the user's Library that are not on this Mac any more.
enum Orphans {
    struct Orphan: Equatable {
        let identifier: String
        /// The word of the identifier that names the app, or all of it if none of them would tell anybody anything.
        let name: String
        let urls: [URL]
    }

    /// What an identifier begins with, which is the end of somebody's address on the internet.
    /// Without one it is only a file with dots in its name.
    private static let endings: Set<String> = ["ai", "app", "at", "biz", "ca", "ch", "cloud", "co", "com", "de", "dev", "dk", "es", "eu", "fi", "fr", "im", "info", "io", "it",
                                               "jp", "me", "net", "nl", "no", "org", "pl", "pro", "se", "sh", "so", "tech", "tv", "uk", "us", "xyz"]
    /// Words that say what a part of an app does, not what the app is called.
    private static let common: Set<String> = ["agent", "app", "client", "desktop", "extension", "helper", "launcher", "mac", "macos", "main", "osx", "service", "shipit",
                                              "updater", "widget"]

    /// Everything that carries the identifier of an app this Mac does not know, together by app.
    ///
    /// An identifier is the only thing that counts, and in doubt an app is taken to be there:
    /// if any app or background service of the same maker is, if macOS knows the app from some
    /// other place, or if something was written there within the last week.
    /// - Parameters:
    ///   - present: The identifiers of all that is installed or running.
    ///   - isKnown: Whether macOS knows an app by an identifier, wherever it lies.
    static func find(in library: URL, system: URL, present: [String], isKnown: (String) -> Bool, now: Int = Int(Date().timeIntervalSince1970)) -> [Orphan] {
        let services = ["LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools"].flatMap { Cleaner.entries(of: system.appending(path: $0)) }.compactMap { identifier(in: $0.lastPathComponent) }
        let makers = Set((present + services).compactMap(maker))
        var found: [String: [URL]] = [:]
        for place in Leftovers.places.map(\.folder) {
            for entry in Cleaner.entries(of: library.appending(path: place)) {
                guard let identifier = identifier(in: entry.lastPathComponent), let maker = maker(of: identifier), !makers.contains(maker) else { continue }
                found[identifier, default: []].append(entry)
            }
        }
        // A helper goes with the app whose identifier its own begins with.
        var apps: [String: [URL]] = [:]
        for identifier in found.keys.sorted(by: { ($0.count, $0) < ($1.count, $1) }) {
            let app = apps.keys.first { identifier.hasPrefix($0 + ".") } ?? identifier
            apps[app, default: []] += found[identifier] ?? []
        }
        return apps.sorted { $0.key < $1.key }.compactMap { identifier, urls -> Orphan? in
            guard !isKnown(identifier), !urls.contains(where: { now - (Disk.measure($0).newest ?? 0) < 7 * 86_400 }) else { return nil }
            let name = name(of: identifier)
            // Its data may lie in a folder that only bears the name of the app.
            let named = ["Application Support", "Caches", "Logs"].map { library.appending(path: $0).appending(path: name) }.filter { folder in
                name.count >= 4 && name != identifier && FileManager.default.fileExists(atPath: folder.path) && !present.contains { Leftovers.plain($0).contains(Leftovers.plain(name)) }
                    && now - (Disk.measure(folder).newest ?? 0) >= 7 * 86_400
            }
            return Orphan(identifier: identifier, name: name, urls: urls.sorted { $0.path < $1.path } + named)
        }
    }

    /// The identifier an entry of a Library is named after, without what kind of file it is and
    /// without the team or the group in front. Nil for any other name, and for Apple's own.
    static func identifier(in entry: String) -> String? {
        var name = entry
        for ending in [".plist", ".savedState", ".binarycookies"] where name.hasSuffix(ending) { name = String(name.dropLast(ending.count)) }
        var words = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if let team = words.first, team.count == 10, team.allSatisfy({ $0.isUppercase || $0.isNumber }) { words.removeFirst() }
        if words.first == "group" { words.removeFirst() }
        guard words.count >= 3, let ending = words.first, endings.contains(ending), words[1] != "apple",
              words.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }) else { return nil }
        return words.joined(separator: ".")
    }

    /// The part of an identifier that says who made it.
    private static func maker(of identifier: String) -> String? {
        let words = identifier.lowercased().split(separator: ".")
        return words.count >= 2 ? words.prefix(2).joined(separator: ".") : nil
    }

    /// The first word that names the app rather than its maker or a part of it. A word full of
    /// digits is a number somebody's tools made up: the whole identifier says more then.
    static func name(of identifier: String) -> String {
        let words = identifier.split(separator: ".").dropFirst(2).map(String.init)
        let telling = words.first { !common.contains($0.lowercased()) && $0.contains(where: \.isLetter) } ?? identifier.split(separator: ".").dropFirst().first.map(String.init)
        return telling.flatMap { $0.filter(\.isNumber).count > 4 ? nil : $0 } ?? identifier
    }
}
