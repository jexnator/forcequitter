import Foundation

/// Finds what fills a disk and comes back by itself: caches, build data, downloads of package
/// managers, old logs. No registry to "repair", nothing to "optimise".
public enum Cleaner {
    enum Place {
        /// Every entry of a folder on its own; the folder stays. With an ending, only those that have it.
        case contents(String, ending: String? = nil)
        /// A file or a folder as a whole, under a name that says more than its own.
        case whole(String, as: String? = nil, warning: String? = nil)
        /// Entries of a folder that nothing was written to for that many days: each on its own,
        /// or under one name as one thing.
        case stale(String, days: Int, as: String? = nil)

        var path: String {
            switch self {
            case .contents(let path, _), .whole(let path, _, _), .stale(let path, _, _): path
            }
        }
    }

    /// Folders in the user's caches that belong to package managers and build tools.
    private static let packageCaches = ["Homebrew", "pnpm", "Yarn", "pip", "CocoaPods", "org.swift.swiftpm", "org.carthage.CarthageKit", "go-build", "node-gyp",
                                        "electron", "electron-builder", "deno", "typescript"]
    /// Browsers that test tools bring along. A build does not fetch them again by itself.
    private static let testBrowsers = ["ms-playwright", "ms-playwright-go", "Cypress"]
    /// Caches of macOS itself that do not carry Apple's prefix. Some of them only show once
    /// Full Disk Access is on.
    private static let systemCaches: Set<String> = ["cloudkit", "familycircle", "familycircled", "gamekit", "geoservices", "passkit"]
    /// Makers who keep the caches of several apps in one folder.
    private static let sharedCaches: Set<String> = ["Google", "JetBrains"]
    /// Caches that hold something nobody makes again, against what the folder is meant for.
    /// JetBrains: https://www.jetbrains.com/help/idea/local-history.html
    private static let warnings: [(prefix: String, warning: String)] = [
        ("jetbrains/", "Holds the local history of your projects"), ("google/androidstudio", "Holds the local history of your projects"),
        ("com.spotify.client", "May hold music for offline use"),
    ]
    /// What Chromium calls its caches inside the data of an app that is built on it.
    private static let webCaches = ["Cache", "Code Cache", "GPUCache", "CachedData", "CachedExtensionVSIXs", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache",
                                    "GrShaderCache", "GraphiteDawnCache", "ShaderCache", "component_crx_cache"]

    static let sources: [(kind: Kind, places: [Place])] = [
        (.logs, [.stale("Library/Logs", days: 14), .stale("Library/Logs/DiagnosticReports", days: 14, as: "Crash reports")]),
        (.updates, [.contents("Library/iTunes/iPhone Software Updates"), .contents("Library/iTunes/iPad Software Updates")]),
        (.mail, [.contents("Library/Containers/com.apple.mail/Data/Library/Mail Downloads")]),
        (.xcode, [.contents("Library/Developer/Xcode/DerivedData")]),
        (.packages, packageCaches.map { .whole("Library/Caches/\($0)") } + [
            .whole(".npm/_cacache", as: "npm"), .whole(".npm/_npx", as: "npx", warning: "What npx started runs from here"), .whole(".bun/install/cache", as: "Bun"), .whole(".yarn/berry/cache", as: "Yarn 2 and later"),
            .whole(".cache/uv", as: "uv"), .whole(".cache/pip", as: "pip"), .whole(".cache/node", as: "Corepack"),
            .whole(".cargo/registry/cache", as: "Cargo"), .whole(".cargo/registry/src", as: "Cargo, unpacked"), .whole(".composer/cache", as: "Composer"),
        ]),
        (.browsers, testBrowsers.map { .whole("Library/Caches/\($0)") } + [.whole(".cache/puppeteer", as: "Puppeteer")]),
        (.simulators, [.contents("Library/Developer/CoreSimulator/Caches"), .contents("Library/Developer/Xcode/iOS DeviceSupport"),
                       .contents("Library/Developer/Xcode/watchOS DeviceSupport"), .contents("Library/Developer/Xcode/tvOS DeviceSupport")]),
        (.builds, [.whole(".gradle/caches", as: "Gradle"), .whole(".m2/repository", as: "Maven", warning: "Also holds what you installed into it yourself")]),
        (.emulators, [.contents(".android/avd", ending: "avd")]),
        (.models, [.whole(".ollama/models", as: "Ollama"), .contents(".lmstudio/models"), .contents(".cache/lm-studio/models"), .contents(".cache/huggingface/hub")]),
        (.devices, [.whole("Library/Developer/CoreSimulator/Devices", as: "Simulated iPhones, iPads and watches")]),
        (.docker, [.whole("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")]),
    ]

    /// A pile is worth a line from this size on: a scan is for what really fills a disk. One
    /// thing in it is from the second one.
    static let floor: Int64 = 1_000_000, crumb: Int64 = 100_000

    /// Looks into every known place and says what is there, with exact sizes. Nothing is changed.
    /// - Parameters:
    ///   - apps: The installed apps, which lend their caches a name.
    ///   - now: Seconds since 1970, for what counts as old.
    static func look(home: URL, apps: [AppBundle] = [], running: Running = Running(), now: Int = Int(Date().timeIntervalSince1970),
                     isCancelled: @escaping @Sendable () -> Bool = { false }) -> [Pile] {
        let library = home.appending(path: "Library")
        var candidates: [Candidate] = appCaches(in: library, apps: apps).map { Candidate(kind: $0.owner.map(running.uses) == true ? .inUse : .caches, item: $0) }
        for (kind, places) in sources {
            candidates += places.flatMap { things(in: $0, of: kind, home: home, apps: apps) }
        }
        candidates += archives(in: library).map { Candidate(kind: .archives, item: $0) }
        let sizes = Disk.measure(candidates.map(\.item.urls), isCancelled: isCancelled)
        var found: [String: [Junk]] = [:], bundles: [String: [Junk]] = [:]
        for (candidate, size) in zip(candidates, sizes) where size.bytes > 0 {
            if let days = candidate.days, now - (size.newest ?? now) <= days * 86_400 { continue }
            let item = candidate.item.sized(size)
            if let bundle = candidate.bundle { bundles[bundle, default: []].append(item) } else { found[candidate.kind.id, default: []].append(item) }
        }
        found[Kind.logs.id, default: []] += bundles.compactMap { title, items in
            guard let newest = items.max(by: { ($0.last?.time ?? 0) < ($1.last?.time ?? 0) }) else { return nil }
            return Junk(url: newest.url, urls: items.map(\.url), title: title, place: newest.place, bytes: items.reduce(0) { $0 + $1.bytes }, last: newest.last)
        }
        return ([.caches] + sources.map(\.kind) + [.archives, .inUse]).compactMap { kind in
            pile(kind, found[kind.id] ?? [], roots: roots(of: kind, home: home))
        }
    }

    private struct Candidate {
        let kind: Kind
        let item: Junk
        /// How long nothing may have been written to it for it to count.
        var days: Int?
        /// The name it is shown under together with others.
        var bundle: String?
    }

    /// A pile of a kind, or nil if it is not worth a line: the largest first, and always in the same order.
    static func pile(_ kind: Kind, _ items: [Junk], roots: [URL]) -> Pile? {
        let pile = Pile(kind: kind, items: items.filter { $0.bytes >= crumb }.sorted { ($1.bytes, $0.id) < ($0.bytes, $1.id) }, roots: roots)
        return pile.bytes >= floor ? pile : nil
    }

    /// The folders removing is allowed in for a kind: nothing outside of them is ever touched.
    static func roots(of kind: Kind, home: URL) -> [URL] {
        switch kind {
        // Once their app is closed, caches that were in use are like any others.
        case .caches, .inUse: ["Library/Caches", "Library/Containers", "Library/Application Support"].map { home.appending(path: $0) }
        case .archives: [home.appending(path: "Library/Developer/Xcode/Archives")]
        default:
            sources.first { $0.kind == kind }?.places.map { place in
                if case .whole(let path, _, _) = place { home.appending(path: path).deletingLastPathComponent() } else { home.appending(path: place.path) }
            } ?? []
        }
    }

    static func entries(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])) ?? []
    }

    // MARK: Known places

    private static func things(in place: Place, of kind: Kind, home: URL, apps: [AppBundle]) -> [Candidate] {
        let url = home.appending(path: place.path)
        switch place {
        case .whole(_, let title, let warning):
            return [Candidate(kind: kind, item: Junk(url: url, title: title, place: (place.path as NSString).deletingLastPathComponent, bytes: 0, warning: warning))]
        case .contents(_, let ending):
            return entries(of: url).filter { $0.lastPathComponent != ".DS_Store" && (ending == nil || $0.pathExtension == ending) }.map { entry in
                // An emulator is a folder and a file of the same name that points to it.
                let urls = ending == "avd" ? [entry, entry.deletingPathExtension().appendingPathExtension("ini")] : nil
                return Candidate(kind: kind, item: Junk(url: entry, urls: urls, title: title(of: entry), place: place.path, bytes: 0))
            }
        case .stale(_, let days, let bundle):
            return entries(of: url).filter { !$0.lastPathComponent.hasPrefix("com.apple.") && $0.lastPathComponent != "DiagnosticReports" }.map { entry in
                Candidate(kind: kind, item: Junk(url: entry, title: app(of: entry.lastPathComponent, among: apps)?.name, place: place.path, bytes: 0), days: days, bundle: bundle)
            }
        }
    }

    /// The name of a thing without what only machines read in it.
    static func title(of url: URL) -> String {
        let name = url.lastPathComponent
        // A folder in Xcode's build data is the project, a dash and 28 letters.
        if let dash = name.lastIndex(of: "-"), name[dash...].count == 29, name[dash...].dropFirst().allSatisfy(\.isLowercase) { return String(name[..<dash]) }
        // A model as its hub names the folder: "models--maker--name".
        if name.hasPrefix("models--") { return name.dropFirst(8).replacingOccurrences(of: "--", with: "/") }
        // An attachment lies alone in a folder that is only a number.
        if url.path.contains("/Mail Downloads/"), let file = entries(of: url).first(where: { !$0.lastPathComponent.hasPrefix(".") }) { return file.lastPathComponent }
        return url.pathExtension == "avd" ? url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ") : name
    }

    /// Xcode keeps them by the day they were made.
    private static func archives(in library: URL) -> [Junk] {
        entries(of: library.appending(path: "Developer/Xcode/Archives")).flatMap { day in
            entries(of: day).filter { $0.pathExtension == "xcarchive" }.map {
                Junk(url: $0, title: $0.deletingPathExtension().lastPathComponent, place: "Library/Developer/Xcode/Archives/" + day.lastPathComponent, bytes: 0)
            }
        }
    }

    // MARK: App caches

    /// The caches of every app that are its own to fill again, one line per app: in the user's
    /// caches, in the containers of sandboxed apps, and where Chromium keeps them in the data
    /// of the many apps that are built on it.
    static func appCaches(in library: URL, apps: [AppBundle]) -> [Junk] {
        var found: [(name: String, folder: URL, urls: [URL])] = []
        for entry in entries(of: library.appending(path: "Caches")) {
            let name = entry.lastPathComponent
            if sharedCaches.contains(name) {
                found += entries(of: entry).filter { !$0.lastPathComponent.hasPrefix(".") }.map { (name + "/" + $0.lastPathComponent, $0, [$0]) }
            } else if isAppCache(name) {
                found.append((name, entry, [entry]))
            }
        }
        for container in entries(of: library.appending(path: "Containers")) where isAppCache(container.lastPathComponent) {
            // An app in a sandbox takes this folder for granted: only what is in it goes.
            let caches = container.appending(path: "Data/Library/Caches"), inside = entries(of: caches)
            if !inside.isEmpty { found.append((container.lastPathComponent, caches, inside)) }
        }
        for (name, folder) in webData(in: library.appending(path: "Application Support")) {
            found.append((name, folder, webCaches.map { folder.appending(path: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }))
        }
        var lines: [String: Junk] = [:]
        for (name, folder, urls) in found {
            let app = app(of: name, among: apps), lowered = name.lowercased(), warning = warnings.first { lowered.hasPrefix($0.prefix) }?.warning
            // What an app keeps in several places is one line, unless one of them needs a warning.
            let title = app?.name ?? (name as NSString).lastPathComponent, key = title + (warning ?? ""), known = lines[key]
            lines[key] = Junk(url: known?.url ?? folder, urls: (known?.urls ?? []) + urls, title: title,
                              place: known?.place ?? "Library" + folder.deletingLastPathComponent().path.dropFirst(library.path.count),
                              bytes: 0, warning: warning, owner: app.map(Owner.app) ?? .folder(name))
        }
        return Array(lines.values)
    }

    /// Whether a folder in the user's caches is an app's to fill again. The system's own stay,
    /// and package managers have a line of their own.
    static func isAppCache(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return !lowered.hasPrefix("com.apple.") && !systemCaches.contains(lowered) && !name.hasPrefix(".") && !(packageCaches + testBrowsers).contains(name)
            && !lowered.hasPrefix("ch.jexnator.forcequitter")
    }

    /// The installed app an entry of the Library belongs to: by its identifier, by its name, or
    /// because it is the only one of the maker the folder is named after.
    static func app(of name: String, among apps: [AppBundle]) -> AppBundle? {
        if let app = apps.filter({ Leftovers.isOwned(name, by: $0.identifier) }).max(by: { $0.identifier.count < $1.identifier.count }) { return app }
        let plain = Leftovers.plain(name), last = Leftovers.plain((name as NSString).lastPathComponent)
        if let app = apps.first(where: { $0.names.contains { [plain, last].contains(Leftovers.plain($0)) } }) { return app }
        guard Orphans.identifier(in: name) == nil else { return nil }
        let made = apps.filter { Leftovers.isMaker(name, of: $0) }
        return made.count == 1 ? made[0] : nil
    }

    /// Folders laid out the way Chromium lays out the data of an app, by the app's name. Its
    /// user data is told by the file "Local State", a profile by what lies in it.
    private static func webData(in support: URL) -> [(name: String, folder: URL)] {
        func names(_ folder: URL) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }
        func isProfile(_ inside: Set<String>) -> Bool { !inside.isDisjoint(with: ["GPUCache", "Code Cache"]) }
        func profiles(_ name: String, _ folder: URL, _ inside: Set<String>) -> [(String, URL)] {
            var found = isProfile(inside) ? [(name, folder)] : []
            if inside.contains("Local State") {
                found += inside.filter { $0 == "Default" || $0.hasPrefix("Profile ") }.map { (name, folder.appending(path: $0)) }.filter { isProfile(names($0.1)) }
            }
            if inside.contains("Partitions") {
                found += entries(of: folder.appending(path: "Partitions")).map { (name, $0) }.filter { isProfile(names($0.1)) }
            }
            return found
        }
        return entries(of: support).filter { !$0.lastPathComponent.hasPrefix("com.apple.") && !$0.lastPathComponent.hasPrefix(".") }.flatMap { entry -> [(name: String, folder: URL)] in
            let name = entry.lastPathComponent, inside = names(entry), own = profiles(name, entry, inside)
            guard own.isEmpty, inside.count < 40 else { return own }
            // Makers keep several apps in one folder of their own.
            return inside.flatMap { part in
                let folder = entry.appending(path: part)
                return profiles(name + "/" + part, folder, names(folder))
            }
        }
    }
}
