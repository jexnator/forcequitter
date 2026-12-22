import AppKit
import ForcequitterKit
import ModuleKit
import Observation
import os
import ProcessesCore
import StorageCore

extension StorageModel {
    struct Settings: Codable, Equatable {
        /// How the list of apps is sorted.
        enum Order: String, Codable, CaseIterable {
            case name, size, used
        }

        /// What a cleaning freed, and when, in seconds since 1970.
        struct Cleaned: Codable, Equatable {
            var bytes: Int64
            var time: Int
        }

        /// A look goes into the folders of cloud services and counts what they keep on this Mac.
        var countsClouds = false
        /// What the user took the tick off has none at the next scan either: single things by
        /// their path, whole kinds by their name.
        var spared: Set<String> = []
        var order = Order.name
        var last: Cleaned?

        init() {}

        /// Settings an earlier version saved lack what came later, which takes its default then.
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            countsClouds = try values.decodeIfPresent(Bool.self, forKey: .countsClouds) ?? false
            spared = try values.decodeIfPresent(Set<String>.self, forKey: .spared) ?? []
            order = try values.decodeIfPresent(Order.self, forKey: .order) ?? .name
            last = try values.decodeIfPresent(Cleaned.self, forKey: .last)
        }
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        /// The home folder, spelled without a link on the way to it, as everything found in it is.
        private static let home = Disk.real(FileManager.default.homeDirectoryForCurrentUser)

        var home = World.home
        /// The volume the user's files are on. `/` itself is the sealed system, which nobody fills.
        var disk = URL(fileURLWithPath: "/System/Volumes/Data")
        var appFolders = [URL(fileURLWithPath: "/Applications"), World.home.appending(path: "Applications")]
        var systemLibrary = URL(fileURLWithPath: "/Library")
        /// Seconds since 1970.
        var now: @Sendable () -> Int = { Int(Date().timeIntervalSince1970) }
        /// Whether Full Disk Access is on.
        var isWholeDiskOpen: @MainActor @Sendable () -> Bool = { Access.isWholeDiskOpen() }
        var volume: @Sendable (URL) -> (total: Int64, free: Int64)? = { Disk.volume(of: $0) }

        /// The apps that are running, by identifier and name.
        var running: @MainActor @Sendable () -> [(identifier: String, name: String)] = {
            NSWorkspace.shared.runningApplications.compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? "") } }
        }
        /// Whether macOS knows an app by an identifier, wherever it lies.
        var isKnown: @Sendable (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        /// Calls back when an app was opened or quit, those without a window as well. Returns how to stop.
        var observe: @MainActor @Sendable (@escaping @MainActor @Sendable () -> Void) -> @MainActor () -> Void = { changed in
            let token = NSWorkspace.shared.observe(\.runningApplications) { _, _ in Task { @MainActor in changed() } }
            return { token.invalidate() }
        }
        /// Asks an app and the helpers it brought along to quit.
        var quit: @MainActor @Sendable (String) -> Void = { identifier in
            NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier.map { Running.isPart($0, of: identifier) } == true }.forEach { $0.terminate() }
        }

        var scan: @Sendable (Scan.Subject, Int, @escaping @Sendable () -> Bool, @escaping @Sendable (Scan.News) -> Void) -> Void = {
            Scan.run($0, now: $1, isCancelled: $2, tell: $3)
        }
        /// A look at a folder that stays out of the cloud folders it is given.
        var look: @Sendable (URL, [String], @escaping @Sendable (Headway) -> Void, @escaping @Sendable () -> Bool) -> SpaceMap? = {
            SpaceScan.look(at: $0, passing: $1, progress: $2, isCancelled: $3)
        }
        var apps: @Sendable ([URL]) -> [AppBundle] = { Leftovers.apps(in: $0) }
        /// Another one as soon as an app came to one of the folders or left it.
        var stamp: @Sendable ([URL]) -> [Int] = { Leftovers.stamp(of: $0) }
        var isOurs: @Sendable (URL) -> Bool = { Leftovers.isOurs($0) }
        var leftovers: @Sendable (AppBundle, [AppBundle], URL, URL) -> [Leftover] = { Leftovers.find(for: $0, among: $1, library: $2, system: $3) }
        var lastOpened: @Sendable (URL) -> Int? = { Disk.lastOpened($0) }
        var size: @Sendable (URL, () -> Bool) -> Int64 = { Disk.size(of: $0, isCancelled: $1) }
        var isThere: @Sendable (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }

        var remove: @Sendable ([URL], Remover.Way, [URL]) -> Remover.Result = { Remover.remove($0, way: $1, within: $2, home: World.home) }
        var putBack: @Sendable ([Remover.Moved]) -> [Remover.Moved] = { Remover.putBack($0) }
        /// Takes a job of the user out of launchd, by the name launchd knows it under.
        var unload: @Sendable (String) -> Void = { Launchd.unload(LaunchdService(domain: Launchd.domain, label: $0)) }

        var reveal: @MainActor @Sendable (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
        var openSettings: @MainActor @Sendable () -> Void = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
        }

        var library: URL { home.appending(path: "Library") }
    }
}

/// Says to work on another thread that it is no longer wanted.
final class Flag: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: false)

    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}

/// What all three pages stand on: the disk as macOS shows it, the settings, and what there is to
/// say for a moment.
@MainActor
@Observable
final class Ground {
    @ObservationIgnored let world: StorageModel.World
    @ObservationIgnored let context: ModuleContext
    private(set) var settings: StorageModel.Settings
    /// Full Disk Access is on. Without it macOS asks for the data of every single app, so
    /// nothing is looked at until it is; asked anew whenever the module comes on screen.
    private(set) var isWholeDiskOpen = false
    private(set) var volume: (total: Int64, free: Int64)?
    /// The apps that are open, up to date for as long as somebody looks at one of the pages.
    private(set) var running = Running()
    /// Stands in the header for a moment, in place of what the page says by itself.
    private(set) var notice: Headline?
    /// Somebody is looking at one of the pages.
    @ObservationIgnored private(set) var isOnScreen = false
    /// An app was opened or quit since they were last read.
    @ObservationIgnored var onApps: () -> Void = {}
    @ObservationIgnored private let preferences: Store<StorageModel.Settings>
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private var watch: Hold?

    init(context: ModuleContext, world: StorageModel.World) {
        self.context = context
        self.world = world
        preferences = Store(file: context.directory.appending(path: "storage.json"))
        settings = preferences.load() ?? StorageModel.Settings()
    }

    /// Somebody came to look at the pages, or left.
    func attend(_ isOnScreen: Bool) {
        self.isOnScreen = isOnScreen
        watch?.release()
        watch = nil
        guard isOnScreen else { return hush() }
        measure()
        readApps()
        watch = context.hold("Notices when an app opens or quits", release: world.observe { [weak self] in self?.readApps() })
    }

    /// Reads which apps are open: what belongs to one of them stays for now.
    func readApps() {
        let now = Running(world.running())
        guard now != running else { return }
        running = now
        onApps()
    }

    /// Asks an app to quit. It may have something to save first; the pages notice once it is gone.
    /// - Parameter what: What can go then.
    func quit(_ app: AppBundle, freeing what: String) {
        world.quit(app.identifier)
        say(Headline(title: "\(app.name) was asked to quit.", detail: "Once it is closed, \(what) can go."))
    }

    /// Asks macOS again whether the disk is open, and says so.
    func canLook() -> Bool {
        isWholeDiskOpen = world.isWholeDiskOpen()
        return isWholeDiskOpen
    }

    /// Reads how full the disk is, which is a single call.
    func measure() {
        volume = world.volume(world.home)
    }

    func change(_ edit: (inout StorageModel.Settings) -> Void) {
        edit(&settings)
        try? preferences.save(settings)
    }

    func say(_ headline: Headline) {
        notice = headline
        noticeEnd?.release()
        noticeEnd = context.after(headline.time) { [weak self] in self?.notice = nil }
    }

    func hush() {
        noticeEnd?.release()
        noticeEnd = nil
        notice = nil
    }

    /// "195 GB free of 494 GB."
    var room: String? {
        volume.map { "\(Bytes.text($0.free)) free of \(Bytes.text($0.total))." }
    }
}
