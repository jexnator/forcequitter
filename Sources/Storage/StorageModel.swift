import AppKit
import ForcequitterKit
import ModuleKit
import Observation
import ProcessesCore
import StorageCore

/// State and behaviour behind Storage: where the room on the disk went, what can go without
/// being missed, and apps that go together with what they left behind.
@MainActor
@Observable
public final class StorageModel {
    enum Area: String, CaseIterable {
        case space, clean, apps

        var title: String {
            switch self {
            case .space: "Space"
            case .clean: "Clean"
            case .apps: "Apps"
            }
        }
    }

    struct Settings: Codable, Equatable {
        /// Removes for good instead of moving to the Trash.
        var skipsTrash = false
        /// A look goes into the folders of cloud services and counts what they keep on this Mac.
        var countsClouds = false

        init() {}

        /// Settings an earlier version saved lack what came later, which takes its default then.
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            skipsTrash = try values.decodeIfPresent(Bool.self, forKey: .skipsTrash) ?? false
            countsClouds = try values.decodeIfPresent(Bool.self, forKey: .countsClouds) ?? false
        }
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        var home = FileManager.default.homeDirectoryForCurrentUser
        /// The volume the user's files are on. `/` itself is the sealed system, which nobody fills.
        var disk = URL(fileURLWithPath: "/System/Volumes/Data")
        var appFolders = [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")]
        var systemLibrary = URL(fileURLWithPath: "/Library")
        /// Whether Full Disk Access is on.
        var isWholeDiskOpen: @MainActor @Sendable () -> Bool = { Access.isWholeDiskOpen() }
        var volume: @Sendable (URL) -> (total: Int64, free: Int64)? = { Disk.volume(of: $0) }
        /// The apps that are running, by identifier and name.
        var running: @MainActor @Sendable () -> [(identifier: String, name: String)] = {
            NSWorkspace.shared.runningApplications.compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? "") } }
        }
        var quit: @MainActor @Sendable (String) -> Void = { identifier in
            NSRunningApplication.runningApplications(withBundleIdentifier: identifier).forEach { $0.terminate() }
        }
        var remove: @Sendable ([URL], Remover.Way, [URL]) -> [URL] = { Remover.remove($0, way: $1, within: $2) }
        /// Takes a job of the user out of launchd, by the name launchd knows it under.
        var unload: @Sendable (String) -> Void = { Launchd.unload(LaunchdService(domain: Launchd.domain, label: $0)) }
        /// A look at a folder that stays out of the cloud folders it is given.
        var scan: @Sendable (URL, [String], (Int, String) -> Void, () -> Bool) -> SpaceMap? = { SpaceScan.look(at: $0, passing: $1, progress: $2, isCancelled: $3) }
        var survey: @Sendable (URL, Set<String>, () -> Bool) -> [Pile] = { Cleaner.survey(home: $0, busy: $1, isCancelled: $2) }
        var apps: @Sendable ([URL]) -> [AppBundle] = { Leftovers.apps(in: $0) }
        var leftovers: @Sendable (AppBundle, [AppBundle], URL, URL) -> [Leftover] = { Leftovers.find(for: $0, among: $1, library: $2, system: $3) }
        var size: @Sendable (URL, () -> Bool) -> Int64 = { Disk.size(of: $0, isCancelled: $1) }
        var reveal: @MainActor @Sendable (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
        var openSettings: @MainActor @Sendable () -> Void = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
        }
    }

    /// Says to work on another thread that it is no longer wanted.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    var area = Area.space
    private(set) var settings: Settings
    /// Full Disk Access is on. Without it macOS asks for the data of every single app, so
    /// nothing is looked at until it is; asked anew whenever the module comes on screen.
    private(set) var isWholeDiskOpen = false
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    // Space
    private(set) var volume: (total: Int64, free: Int64)?
    private(set) var map: SpaceMap?
    /// The way from the folder that was looked at to the one that is shown.
    private(set) var trail: [Node] = [] {
        didSet { picked = nil }
    }
    /// The line the arrow keys are on, in the folder that is shown.
    private(set) var picked: Int?
    private(set) var isScanning = false
    /// How far the look is: how many files and folders, and where.
    private(set) var progress: (entries: Int, place: String) = (0, "")

    // Clean
    /// What the last look found; nil before the first one.
    private(set) var piles: [Pile]?
    private(set) var ticked: Set<String> = []
    private(set) var opened: Set<String> = []
    private(set) var isSurveying = false
    /// The next press cleans: the one before it only asked.
    private(set) var isArmed = false

    // Apps
    private(set) var apps: [AppBundle] = []
    private(set) var sizes: [String: Int64] = [:]
    var search = ""
    private(set) var chosen: AppBundle.ID?
    private(set) var leftovers: [Leftover] = []
    /// Leftovers the user wants to keep.
    private(set) var kept: Set<String> = []
    private(set) var isLookingForLeftovers = false

    @ObservationIgnored private let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let preferences: Store<Settings>
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private var armedEnd: Hold?
    @ObservationIgnored private var scan: (flag: Flag, hold: Hold)?
    @ObservationIgnored private var survey: Flag?
    @ObservationIgnored private var hasListedApps = false
    @ObservationIgnored private var hasSizedApps = false

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World())
    }

    init(context: ModuleContext, world: World) {
        self.context = context
        self.world = world
        preferences = Store(file: context.directory.appending(path: "storage.json"))
        settings = preferences.load() ?? Settings()
    }

    // MARK: Lifecycle

    public func start() {}

    /// Nothing runs by itself: a look is taken when the user asks for one. Coming on screen only
    /// reads how full the disk is and whether macOS opened it, which is two calls.
    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            disarm()
            return clearNotice()
        }
        volume = world.volume(world.home)
        if canLook(), area == .apps { listApps() }
    }

    public func stop() {}

    /// Asks macOS again whether the disk is open, and says so.
    private func canLook() -> Bool {
        isWholeDiskOpen = world.isWholeDiskOpen()
        return isWholeDiskOpen
    }

    func setSkipsTrash(_ isOn: Bool) {
        settings.skipsTrash = isOn
        try? preferences.save(settings)
        disarm()
    }

    /// Lets a look into the cloud folders or keeps it out, and shows the picture that way.
    func setCountsClouds(_ isOn: Bool) {
        settings.countsClouds = isOn
        try? preferences.save(settings)
        if let map, !isScanning { look(at: map.location) }
    }

    var way: Remover.Way { settings.skipsTrash ? .forGood : .trash }

    // MARK: Space

    var homeFolder: URL { world.home }
    var diskFolder: URL { world.disk }

    /// The folder that is shown.
    var shown: Node? { trail.last }

    /// Where the folder that is shown, or something in it, lies on disk.
    func location(of node: Node? = nil) -> URL? {
        guard let map else { return nil }
        let folder = trail.dropFirst().reduce(map.location) { $0.appending(path: $1.name) }
        return node.map { folder.appending(path: $0.name) } ?? folder
    }

    func look(at location: URL) {
        guard !isScanning, canLook() else { return }
        let flag = Flag()
        scan = (flag, context.hold("Looks at where the room on the disk went") { flag.set() })
        isScanning = true
        progress = (0, "")
        let world = world, clouds = settings.countsClouds ? [] : SpaceScan.clouds(of: world.home, seenFrom: location)
        Task.detached { [weak self] in
            let map = world.scan(location, clouds, { entries, place in
                Task { @MainActor in if self?.isScanning == true { self?.progress = (entries, place) } }
            }, { flag.isSet })
            await self?.took(map, flag)
        }
    }

    private func took(_ map: SpaceMap?, _ flag: Flag) {
        guard scan?.flag === flag else { return }
        let hold = scan?.hold
        scan = nil
        hold?.release()
        isScanning = false
        guard let map else { return }
        self.map = map
        trail = [map.root]
        volume = world.volume(world.home)
    }

    func stopLooking() {
        guard let scan else { return }
        self.scan = nil
        scan.hold.release()
        isScanning = false
    }

    /// What the arrow keys picked.
    var pickedNode: Node? {
        picked.flatMap { index in shown.flatMap { $0.children.indices.contains(index) ? $0.children[index] : nil } }
    }

    /// Moves the pick up or down the list, and lets go of it with nil.
    func pick(_ step: Int?) {
        guard let step, let count = shown?.children.count, count > 0 else { return picked = nil }
        picked = min(max((picked ?? (step > 0 ? -1 : count)) + step, 0), count - 1)
    }

    /// Goes into a folder of the one that is shown.
    func enter(_ node: Node) {
        guard node.isFolder, !node.children.isEmpty, shown?.children.contains(where: { $0 === node }) == true else { return }
        trail.append(node)
    }

    /// Goes back up to a folder of the trail.
    func leave(to depth: Int) {
        guard depth >= 0, depth < trail.count - 1 else { return }
        trail.removeSubrange((depth + 1)...)
    }

    func reveal(_ node: Node) {
        if let url = location(of: node) { world.reveal(url) }
    }

    /// Moves something the map shows to the Trash, from where it can be brought back.
    func trash(_ node: Node) {
        guard let map, let url = location(of: node), shown?.children.contains(where: { $0 === node }) == true else { return }
        guard world.remove([url], .trash, [map.location]).isEmpty else {
            return show(Headline(title: "\(node.name) stayed where it is.", detail: "macOS holds it, or it is in use.", isAlert: true))
        }
        // The map is put right instead of looked at again; setting the trail anew shows it.
        SpaceScan.drop(node, from: trail)
        trail = Array(trail)
        volume = world.volume(world.home)
        show(Headline(title: "\(node.name) is in the Trash.", detail: "\(Bytes.text(node.bytes)) are free once the Trash is emptied."))
    }

    func openSettings() {
        world.openSettings()
    }

    // MARK: Clean

    /// Finds what can go and how much room it takes. Nothing is changed.
    func lookForJunk() {
        guard !isSurveying, canLook() else { return }
        let flag = Flag(), world = world, busy = Cleaner.busy(world.running())
        survey = flag
        isSurveying = true
        disarm()
        let hold = context.hold("Adds up what could be cleaned") { flag.set() }
        Task.detached { [weak self] in
            let piles = world.survey(world.home, busy) { flag.isSet }
            await self?.found(piles, flag, hold)
        }
    }

    private func found(_ piles: [Pile], _ flag: Flag, _ hold: Hold) {
        // Asked before the hold is let go, which sets the flag like a stop does.
        let wasCalledOff = flag.isSet
        hold.release()
        guard survey === flag else { return }
        survey = nil
        isSurveying = false
        guard !wasCalledOff else { return }
        // What was ticked stays ticked across looks; a first look ticks what is suggested.
        if self.piles == nil { ticked = Set(piles.filter { $0.source.isSuggested && !$0.source.isShownOnly }.map(\.id)) }
        ticked.formIntersection(piles.filter { !$0.source.isShownOnly }.map(\.id))
        self.piles = piles
    }

    func toggle(_ pile: Pile) {
        guard !pile.source.isShownOnly else { return }
        ticked.formSymmetricDifference([pile.id])
        disarm()
    }

    func toggleOpen(_ pile: Pile) {
        opened.formSymmetricDifference([pile.id])
    }

    /// The room that is freed by what is ticked.
    var selectedBytes: Int64 {
        (piles ?? []).filter { ticked.contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }

    /// The first press asks, the second one cleans.
    func clean() {
        guard let piles, selectedBytes > 0, !isSurveying else { return }
        guard isArmed else { return arm() }
        disarm()
        let chosen = piles.filter { ticked.contains($0.id) }, bytes = selectedBytes, way = way, world = world
        let urls = chosen.flatMap { $0.items.map(\.url) }, roots = chosen.flatMap { Cleaner.roots(of: $0.source, home: world.home) }
        isSurveying = true
        let hold = context.hold("Cleans what was ticked") {}
        Task.detached { [weak self] in
            let stayed = world.remove(urls, way, roots)
            let left = stayed.reduce(Int64(0)) { $0 + world.size($1) { false } }
            await self?.cleaned(bytes - left, stayed.count, way, hold)
        }
    }

    private func cleaned(_ bytes: Int64, _ stayed: Int, _ way: Remover.Way, _ hold: Hold) {
        hold.release()
        isSurveying = false
        volume = world.volume(world.home)
        let rest = stayed == 0 ? "" : stayed == 1 ? " 1 thing stayed: in use, or held by macOS." : " \(stayed) things stayed: in use, or held by macOS."
        show(Headline(title: way == .trash ? "\(Bytes.text(bytes)) moved to the Trash." : "\(Bytes.text(bytes)) freed.",
                      detail: (way == .trash ? "The room is free once the Trash is emptied." : "Gone for good.") + rest, isAlert: bytes <= 0))
        if bytes > 0 { context.host.acknowledge() }
        lookForJunk()
    }

    private func arm() {
        // The question takes the place of whatever was said before.
        clearNotice()
        isArmed = true
        armedEnd?.release()
        armedEnd = context.after(6) { [weak self] in self?.isArmed = false }
    }

    private func disarm() {
        armedEnd?.release()
        armedEnd = nil
        isArmed = false
    }

    // MARK: Apps

    /// The apps to show: all of them, or those whose name holds what was typed.
    var listed: [AppBundle] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty ? apps : apps.filter { $0.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    var chosenApp: AppBundle? { apps.first { $0.id == chosen } }

    /// Leftovers that go with the app: those in the user's Library that are not kept.
    var going: [Leftover] { leftovers.filter { !$0.isSystemWide && !kept.contains($0.id) } }

    func isRunning(_ app: AppBundle) -> Bool {
        world.running().contains { $0.identifier == app.identifier }
    }

    /// Lists the apps once. How much room each takes is added up only for their page, while
    /// the list is already shown: the palette needs their names, not a walk through all of them.
    /// - Parameter sizes: Also add up their sizes.
    func listApps(sizes: Bool = true) {
        let needsList = !hasListedApps, needsSizes = sizes && !hasSizedApps
        guard needsList || needsSizes, canLook() else { return }
        hasListedApps = true
        if needsSizes { hasSizedApps = true }
        let world = world, flag = Flag(), known = apps
        let hold = context.hold(needsSizes ? "Lists the apps and their sizes" : "Lists the apps") { flag.set() }
        Task.detached { [weak self] in
            let apps = needsList ? world.apps(world.appFolders) : known
            if needsList { await self?.listed(apps) }
            for app in apps where needsSizes && !flag.isSet {
                let bytes = world.size(app.url) { flag.isSet }
                await self?.sized(app, bytes)
            }
            await MainActor.run { hold.release() }
        }
    }

    private func listed(_ apps: [AppBundle]) {
        self.apps = apps
    }

    private func sized(_ app: AppBundle, _ bytes: Int64) {
        sizes[app.id] = bytes
    }

    /// Picks an app and looks for what it left in the Library.
    func choose(_ app: AppBundle?) {
        disarm()
        guard let app, app.id != chosen else {
            chosen = nil
            return leftovers = []
        }
        chosen = app.id
        leftovers = []
        kept = []
        isLookingForLeftovers = true
        let world = world, apps = apps
        Task.detached { [weak self] in
            let found = world.leftovers(app, apps, world.home.appending(path: "Library"), world.systemLibrary).map { leftover in
                var leftover = leftover
                // A size that came with it is taken as it is; otherwise it is added up now.
                if leftover.bytes == 0 { leftover.bytes = world.size(leftover.url) { false } }
                return leftover
            }.sorted { ($0.isSystemWide ? 1 : 0, $1.bytes) < ($1.isSystemWide ? 1 : 0, $0.bytes) }
            await self?.found(found, for: app)
        }
    }

    private func found(_ leftovers: [Leftover], for app: AppBundle) {
        guard chosen == app.id else { return }
        self.leftovers = leftovers
        isLookingForLeftovers = false
    }

    func toggle(_ leftover: Leftover) {
        guard !leftover.isSystemWide else { return }
        kept.formSymmetricDifference([leftover.id])
        disarm()
    }

    func reveal(_ url: URL) {
        world.reveal(url)
    }

    func quit(_ app: AppBundle) {
        world.quit(app.identifier)
        show(Headline(title: "\(app.name) was asked to quit.", detail: "Once it is closed, it can go."))
    }

    /// Removes the app and what goes with it. The first press asks, the second one removes.
    func uninstall() {
        guard let app = chosenApp, !isLookingForLeftovers else { return }
        guard !isRunning(app) else {
            return show(Headline(title: "\(app.name) is running.", detail: "Quit it first: an app that runs writes its files right back.", isAlert: true,
                                 offer: .init("Quit it") { [weak self] in self?.quit(app) }))
        }
        guard isArmed else { return arm() }
        disarm()
        let going = going, way = way, world = world
        let library = world.home.appending(path: "Library")
        // Only where apps live and in the places of the Library the leftovers were found in.
        let roots = [app.url.deletingLastPathComponent()] + Set(going.map(\.place)).map { library.appending(path: $0) }
        let bytes = (sizes[app.id] ?? 0) + going.reduce(0) { $0 + $1.bytes }
        Task.detached { [weak self] in
            // A job launchd still has loaded would keep running from a file that is gone: it is
            // taken out first, by the name its own file gives it.
            for agent in going where agent.place == "LaunchAgents" {
                if let label = Leftovers.label(of: agent.url) { world.unload(label) }
            }
            let stayed = world.remove([app.url] + going.map(\.url), way, roots)
            await self?.uninstalled(app, bytes, going.count, stayed, way)
        }
    }

    private func uninstalled(_ app: AppBundle, _ bytes: Int64, _ count: Int, _ stayed: [URL], _ way: Remover.Way) {
        volume = world.volume(world.home)
        guard !stayed.contains(app.url) else {
            // Nothing else is said to be gone when the app itself is still there.
            return show(Headline(title: "\(app.name) itself stayed.", detail: "It belongs to the administrator. The Finder removes it with your password.", isAlert: true,
                                 offer: .init("Show") { [weak self] in self?.world.reveal(app.url) }))
        }
        apps.removeAll { $0.id == app.id }
        sizes[app.id] = nil
        chosen = nil
        leftovers = []
        let with = count == 0 ? "" : count == 1 ? " with 1 leftover" : " with \(count) leftovers"
        show(Headline(title: way == .trash ? "\(app.name) is in the Trash." : "\(app.name) is gone.",
                      detail: Bytes.text(bytes) + with + (stayed.isEmpty ? "." : ". \(stayed.count) of them stayed: macOS holds them.")))
        context.host.acknowledge()
    }

    // MARK: Notices

    private func show(_ headline: Headline) {
        notice = headline
        noticeEnd?.release()
        noticeEnd = context.after(headline.isAlert || headline.offer != nil ? 10 : 6) { [weak self] in self?.notice = nil }
    }

    private func clearNotice() {
        noticeEnd?.release()
        noticeEnd = nil
        notice = nil
    }
}
