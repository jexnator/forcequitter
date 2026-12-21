import Foundation

/// Something that can go: a file or a folder, with the room it takes.
public struct Junk: Identifiable, Equatable, Sendable {
    public let url: URL
    public let bytes: Int64

    public var id: String { url.path }

    public init(url: URL, bytes: Int64) {
        self.url = url
        self.bytes = bytes
    }
}

/// One kind of thing that fills a disk without being missed, and where it lies.
public struct Source: Identifiable, Sendable {
    enum Place: Sendable {
        /// Every entry of a folder goes on its own; the folder stays.
        case contents(String)
        /// A file or a folder that goes as a whole.
        case whole(String)
        /// Entries of a folder that nothing was written to for that many days.
        case stale(String, days: Int)
    }

    public let id: String
    public let title: String
    public let detail: String
    public let symbol: String
    /// Ticked from the start: it comes back by itself, and quickly.
    public let isSuggested: Bool
    /// Shown with its size and never removed: what is in it would be lost.
    public let isShownOnly: Bool
    /// Below the home folder.
    let places: [Place]
}

/// What a look found for one source.
public struct Pile: Identifiable, Sendable {
    public let source: Source
    /// Largest first.
    public let items: [Junk]

    public init(source: Source, items: [Junk]) {
        self.source = source
        self.items = items
    }

    public var id: String { source.id }
    public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
}

/// Finds what really fills a disk and comes back by itself: caches, build data, downloads of
/// package managers, old logs. No registry to "repair", nothing to "optimise".
public enum Cleaner {
    /// Folders in the user's caches that belong to a source of their own.
    private static let packageCaches = ["Homebrew", "pnpm", "Yarn", "pip", "CocoaPods", "org.swift.swiftpm", "org.carthage.CarthageKit"]
    /// Caches of macOS itself that do not carry Apple's prefix. Some of them only show once
    /// Full Disk Access is on.
    private static let systemCaches: Set<String> = ["cloudkit", "familycircle", "familycircled", "gamekit", "geoservices", "passkit"]

    public static let sources: [Source] = [
        Source(id: "xcode", title: "Xcode build data", detail: "Every project builds again what it needs", symbol: "hammer", isSuggested: true, isShownOnly: false,
               places: [.contents("Library/Developer/Xcode/DerivedData")]),
        Source(id: "packages", title: "Package downloads", detail: "Homebrew, npm, Yarn, pip and more: fetched again", symbol: "shippingbox", isSuggested: true,
               isShownOnly: false,
               places: packageCaches.map { .whole("Library/Caches/\($0)") } + [.whole(".npm/_cacache"), .whole(".bun/install/cache"), .whole(".cache/uv"), .whole(".cache/pip")]),
        Source(id: "caches", title: "App caches", detail: "Of apps that are closed. They fill them again", symbol: "square.stack.3d.up", isSuggested: true,
               isShownOnly: false,
               places: [.contents("Library/Caches")]),
        Source(id: "logs", title: "Old logs", detail: "Nothing wrote to them for two weeks", symbol: "doc.text", isSuggested: true, isShownOnly: false,
               places: [.stale("Library/Logs", days: 14)]),
        Source(id: "simulators", title: "Simulator and device data", detail: "Caches and device support files; downloaded again", symbol: "iphone",
               isSuggested: false, isShownOnly: false,
               places: [.contents("Library/Developer/CoreSimulator/Caches"), .contents("Library/Developer/Xcode/iOS DeviceSupport")]),
        Source(id: "builds", title: "Gradle and Maven", detail: "Downloaded libraries; the next build fetches them", symbol: "cube", isSuggested: false, isShownOnly: false,
               places: [.whole(".gradle/caches"), .whole(".m2/repository")]),
        Source(id: "docker", title: "Docker's disk", detail: "Holds every image and volume. Docker itself shrinks it", symbol: "externaldrive", isSuggested: false,
               isShownOnly: true, places: [.whole("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")]),
    ]

    /// A pile is worth a line from this size on: the cleaner is for what really fills a disk.
    static let floor: Int64 = 1_000_000

    /// What tells that a cache is in use: the identifier of every app that is running, and the
    /// first word of its name, which is how makers call their folders ("BraveSoftware").
    public static func busy(_ apps: [(identifier: String, name: String)]) -> Set<String> {
        Set(apps.flatMap { app in
            [app.identifier.lowercased()] + (app.name.split(separator: " ").first.map { [$0.lowercased()] } ?? []).filter { $0.count >= 4 }
        })
    }

    /// Looks at every source and says what is there, with exact sizes. Nothing is changed.
    /// - Parameters:
    ///   - home: The home folder to look in.
    ///   - busy: What `busy(_:)` made of the apps that are running: their caches stay, they are in use.
    ///   - now: Seconds since 1970, for what counts as old.
    public static func survey(home: URL, busy: Set<String> = [], now: Int = Int(Date().timeIntervalSince1970), isCancelled: () -> Bool = { false }) -> [Pile] {
        sources.compactMap { source -> Pile? in
            var found: [URL] = []
            for place in source.places {
                switch place {
                case .whole(let path):
                    found.append(home.appending(path: path))
                case .contents(let path):
                    found += entries(of: home.appending(path: path)).filter { source.id != "caches" || isAppCache($0.lastPathComponent, busy: busy) }
                case .stale(let path, let days):
                    found += entries(of: home.appending(path: path)).filter { entry in
                        !entry.lastPathComponent.hasPrefix("com.apple.") && Disk.newest(in: entry).map { now - $0 > days * 86_400 } ?? false
                    }
                }
            }
            let items = found.compactMap { url -> Junk? in
                guard !isCancelled() else { return nil }
                let bytes = Disk.size(of: url, isCancelled: isCancelled)
                return bytes > 0 ? Junk(url: url, bytes: bytes) : nil
            }.sorted { $0.bytes > $1.bytes }
            let pile = Pile(source: source, items: items)
            return pile.bytes >= floor ? pile : nil
        }
    }

    /// The folders removing is allowed in for a source: nothing outside of them is ever touched.
    public static func roots(of source: Source, home: URL) -> [URL] {
        source.places.map { place in
            switch place {
            case .contents(let path), .stale(let path, _): home.appending(path: path)
            case .whole(let path): home.appending(path: path).deletingLastPathComponent()
            }
        }
    }

    /// Whether a folder in the user's caches is an app's to fill again. The system's own stay,
    /// and so do those of apps that are running and of package managers, which have their own line.
    static func isAppCache(_ name: String, busy: Set<String>) -> Bool {
        let lowered = name.lowercased()
        return !lowered.hasPrefix("com.apple.") && !systemCaches.contains(lowered) && !name.hasPrefix(".") && !packageCaches.contains(name)
            && lowered != "ch.jexnator.forcequitter" && !busy.contains { lowered.contains($0) }
    }

    private static func entries(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])) ?? []
    }
}
