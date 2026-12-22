import Foundation
import ModuleKit
import Observation
import ProcessesCore
import StorageCore

/// The state behind the Apps page: every app that can go, with what it left behind.
@MainActor
@Observable
final class Uninstaller {
    typealias Order = StorageModel.Settings.Order

    private(set) var apps: [AppBundle] = []
    private(set) var sizes: [AppBundle.ID: Int64] = [:]
    /// When each was last opened, as far as Spotlight remembers, in seconds since 1970.
    private(set) var opened: [AppBundle.ID: Int] = [:]
    var search = ""
    private(set) var chosen: AppBundle.ID?
    private(set) var leftovers: [Leftover] = []
    /// Leftovers the user wants to keep.
    private(set) var kept: Set<Leftover.ID> = []
    private(set) var isLookingForLeftovers = false
    /// The chosen app belongs to the whole Mac: the Finder removes it, with the user's password.
    private(set) var isForeign = false
    /// An app that went another way while it was chosen, and what it left here.
    private(set) var farewell: (app: AppBundle, leftovers: [Leftover])?

    @ObservationIgnored private let ground: Ground
    @ObservationIgnored private let bin: Bin
    /// The folders of apps as they were when the list was read, and whether that is still going on.
    @ObservationIgnored private var stamp: [Int]?
    @ObservationIgnored private var isListing = false
    @ObservationIgnored private var hasSized = false
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// What left the list, to go back to its place if it is put back.
    @ObservationIgnored private var gone: [Junk.ID: AppBundle] = [:]
    /// An app somebody led here for, by its path, until the apps are listed.
    @ObservationIgnored private var wanted: String?

    init(ground: Ground, bin: Bin) {
        self.ground = ground
        self.bin = bin
    }

    // MARK: List

    /// The apps to show: all of them, or those whose name holds what was typed.
    var listed: [AppBundle] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        let found = needle.isEmpty ? apps : apps.filter { $0.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        switch ground.settings.order {
        case .name: return found
        case .size: return found.sorted { (sizes[$1.id] ?? -1, $0.name) < (sizes[$0.id] ?? -1, $1.name) }
        // Those nobody opened for longest first. Of an app Spotlight knows nothing about, nobody can say so.
        case .used: return found.sorted { (opened[$0.id] ?? .max, $0.name) < (opened[$1.id] ?? .max, $1.name) }
        }
    }

    func sort(by order: Order) {
        ground.change { $0.order = order }
    }

    /// Lists the apps, and anew once one came or went. How much room each takes is added up only
    /// for their page, while the list is already shown: the palette needs their names, not a walk
    /// through all of them.
    /// - Parameter isPage: The page is on screen, which shows sizes as well.
    func list(isPage: Bool = true) {
        let world = ground.world, now = world.stamp(world.appFolders), needsList = now != stamp, needsSizes = isPage && (needsList || !hasSized)
        guard needsList || needsSizes, ground.canLook() else { return }
        (stamp, hasSized) = (now, needsSizes)
        if needsList { isListing = true }
        let flag = Flag(), before = reading
        let hold = ground.context.hold(needsSizes ? "Lists the apps and their sizes" : "Lists the apps") { flag.set() }
        reading = Task { [weak self] in
            // The sizes are those of the list that is read right now, if there is one.
            await before?.value
            if needsList {
                let found = await background { world.apps(world.appFolders).map { (app: $0, opened: world.lastOpened($0.url)) } }
                self?.took(found.map(\.app), Dictionary(uniqueKeysWithValues: found.compactMap { entry in entry.opened.map { (entry.app.id, $0) } }))
            }
            for app in self?.apps ?? [] where needsSizes && !flag.isSet && self?.sizes[app.id] == nil {
                let bytes = await background { world.size(app.url) { flag.isSet } }
                self?.sizes[app.id] = bytes
            }
            hold.release()
        }
    }

    private func took(_ found: [AppBundle], _ opened: [AppBundle.ID: Int]) {
        // One that was updated has another size by now, and one that went another way while it was
        // chosen left something behind.
        for app in apps where !found.contains(app) { sizes[app.id] = nil }
        if let app = chosenApp, !found.contains(where: { $0.id == app.id }) {
            let left = going
            (chosen, leftovers, kept) = (nil, [], [])
            farewell = left.isEmpty ? nil : (app, left)
        }
        (apps, self.opened, isListing) = (found, opened, false)
        if let path = wanted { show(path) }
    }

    /// Shows an app by its path, as soon as the apps are listed.
    func show(_ path: String) {
        guard !isListing, !apps.isEmpty else { return wanted = path }
        wanted = nil
        search = ""
        guard let app = apps.first(where: { $0.id == path }) else {
            return ground.say(Headline(title: "\(Location.name(of: path)) is not Storage's to remove.",
                                       detail: Location.isSystem(path) ? "It is part of macOS." : "Only what somebody put into Applications can go from here.", isAlert: true))
        }
        if chosen != app.id { choose(app) }
    }

    // MARK: One app

    var chosenApp: AppBundle? { apps.first { $0.id == chosen } }

    /// Leftovers that go with the app: those in the user's Library that are not kept.
    var going: [Leftover] { leftovers.filter { !$0.isSystemWide && !kept.contains($0.id) } }

    /// The room of the chosen app with all that goes with it.
    var bytes: Int64 { (chosen.flatMap { sizes[$0] } ?? 0) + going.reduce(0) { $0 + $1.bytes } }

    func isRunning(_ app: AppBundle) -> Bool { ground.running.uses(.app(app)) }

    /// Picks an app and looks for what it left in the Library. The same one again lets go of it.
    func choose(_ app: AppBundle?) {
        guard bin.work == nil else { return }
        ground.hush()
        bin.dismiss()
        (leftovers, kept, farewell) = ([], [], nil)
        guard let app, app.id != chosen else { return chosen = nil }
        chosen = app.id
        isForeign = !ground.world.isOurs(app.url)
        isLookingForLeftovers = true
        let world = ground.world, apps = apps, needsSize = sizes[app.id] == nil
        Task { [weak self] in
            let (found, size) = await background {
                let found = world.leftovers(app, apps, world.library, world.systemLibrary).map { leftover in
                    var leftover = leftover
                    // A size that came with it is taken as it is; otherwise it is added up now.
                    if leftover.bytes == 0 { leftover.bytes = world.size(leftover.url) { false } }
                    return leftover
                }
                return (found.sorted { ($0.isSystemWide ? 1 : 0, $1.bytes) < ($1.isSystemWide ? 1 : 0, $0.bytes) }, needsSize ? world.size(app.url) { false } : nil)
            }
            self?.found(found, size, for: app)
        }
    }

    private func found(_ leftovers: [Leftover], _ size: Int64?, for app: AppBundle) {
        if let size { sizes[app.id] = size }
        guard chosen == app.id else { return }
        self.leftovers = leftovers
        isLookingForLeftovers = false
    }

    func toggle(_ leftover: Leftover) {
        if !leftover.isSystemWide { kept.formSymmetricDifference([leftover.id]) }
    }

    func quit(_ app: AppBundle) { ground.quit(app, freeing: "it") }

    /// Moves the chosen app and what goes with it to the Trash, from where all of it can be put back.
    func uninstall() {
        guard let app = chosenApp, !isLookingForLeftovers, bin.work == nil else { return }
        ground.readApps()
        guard !isRunning(app) else {
            return ground.say(Headline(title: "\(app.name) is open.", detail: "Quit it first: an open app writes its files right back.", isAlert: true,
                                       offer: .init("Quit it") { [weak self] in self?.quit(app) }))
        }
        let going = going
        guard !isForeign else {
            ground.world.reveal(app.url)
            let next = Headline(title: "Press ⌘⌫ in the Finder.", detail: "It asks for your password." + (going.isEmpty ? "" : " What \(app.name) left can go here after that."), time: 8)
            // The Finder comes to the front, and the panel closes. What to do there is said after that,
            // so that it stands below the menu bar.
            ground.context.after(0.5) { [host = ground.context.host] in host.announce(next) }
            return
        }
        // Only where the app lies and in the places of the Library the leftovers were found in.
        bin.take([Bin.Errand(junk: Junk(url: app.url, urls: [app.url] + going.map(\.url), title: app.name, bytes: bytes, owner: .app(app)), fate: .trashed,
                             roots: [app.url.deletingLastPathComponent()] + places(of: going))])
    }

    /// Moves what an app left that went another way to the Trash.
    func clearUp() {
        guard let (app, left) = farewell, bin.work == nil else { return }
        farewell = nil
        let junk = Junk(url: left[0].url, urls: left.map(\.url), title: "What \(app.name) left", bytes: left.reduce(0) { $0 + $1.bytes }, owner: .app(app))
        bin.take([Bin.Errand(junk: junk, fate: .trashed, roots: places(of: left))])
    }

    private func places(of leftovers: [Leftover]) -> [URL] {
        Set(leftovers.map(\.place)).sorted().map { ground.world.library.appending(path: $0) }
    }

    /// Something left the disk: if it was an app, it leaves the list.
    func left(_ errand: Bin.Errand, _ thrown: Bin.Thrown?) {
        guard let index = apps.firstIndex(where: { errand.junk.urls.contains($0.url) }) else { return }
        if chosen == apps[index].id { (chosen, leftovers, kept) = (nil, [], []) }
        gone[errand.junk.id] = apps.remove(at: index)
    }

    /// Something came back from the Trash: if it was an app, it is listed again.
    func back(_ thrown: Bin.Thrown) {
        guard let app = gone.removeValue(forKey: thrown.junk.id) else { return }
        apps = (apps + [app]).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

// MARK: Words

extension Uninstaller {
    var headline: Headline {
        // What just happened comes first, and ends with the next pick.
        if let headline = bin.headline { return headline }
        if let app = chosenApp {
            if isLookingForLeftovers { return Headline(title: app.name, detail: "Looking for what it left behind.") }
            return Headline(title: "\(app.name): \(Bytes.text(bytes))", detail: going.isEmpty ? "It left nothing behind." : "With \(Self.count(going.count)) in the Library.")
        }
        if let (app, left) = farewell {
            return Headline(title: "\(app.name) is gone.", detail: "\(Bytes.text(left.reduce(0) { $0 + $1.bytes })) it left in the Library \(left.count == 1 ? "is" : "are") still here.",
                            offer: .init("Clean up") { [weak self] in self?.clearUp() })
        }
        guard !apps.isEmpty else { return Headline(title: "Reading the apps.") }
        return Headline(title: apps.count == 1 ? "1 app can go." : "\(apps.count) apps can go.", detail: "Each with what it left in the Library.")
    }

    static func count(_ leftovers: Int) -> String { leftovers == 1 ? "1 leftover" : "\(leftovers) leftovers" }
}
