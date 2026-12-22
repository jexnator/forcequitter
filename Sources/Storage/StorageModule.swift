import DesignKit
import ModuleKit
import StorageCore
import SwiftUI

/// Storage: one scan finds everything that can go, a map shows where the room on the disk went,
/// and apps go together with what they left behind.
public enum StorageModule {
    public static let manifest = ModuleManifest(
        id: "storage", title: "Storage", symbol: "internaldrive",
        summary: "Clean up, see what fills the disk, uninstall apps"
    ) { StorageModel(context: $0) }
}

extension StorageModel: ForcequitterModule {
    public var headline: Headline {
        guard ground.isWholeDiskOpen else {
            return Headline(title: "macOS keeps most of the disk to itself.", detail: "One switch opens it: Full Disk Access.", isAlert: true,
                            offer: .init("Open settings") { [ground] in ground.world.openSettings() })
        }
        if let notice = ground.notice { return notice }
        switch area {
        case .clean: return sweep.headline
        case .space: return atlas.isLooking ? atlas.headline : bin.headline ?? atlas.headline
        case .apps: return uninstaller.headline
        }
    }

    public var scopes: [Scope] {
        Area.allCases.map { Scope(id: $0.rawValue, title: $0.title) }
    }

    public var scope: Scope.ID {
        get { area.rawValue }
        set {
            area = Area(rawValue: newValue) ?? .clean
            if area == .apps { uninstaller.list() }
        }
    }

    /// The text field narrows down lists: the apps, and what lies on an open shelf.
    public var isSearchable: Bool { ground.isWholeDiskOpen && (area == .apps || area == .clean && sweep.shelf != nil) }

    public var query: String {
        get { area == .apps ? uninstaller.search : sweep.filter }
        set { if area == .apps { uninstaller.search = newValue } else { sweep.filter = newValue } }
    }

    public var prompt: String { area == .apps ? "Search apps" : "Search \(sweep.shelf?.title.lowercased() ?? "")" }

    // MARK: Actions

    public var actions: [Action] {
        guard ground.isWholeDiskOpen else {
            return [Action(id: "storage.access", symbol: "lock.open", label: "Open the settings for Full Disk Access", role: .primary) { [ground] in ground.world.openSettings() }]
        }
        switch area {
        case .clean: return cleanActions
        case .space: return spaceActions
        case .apps:
            if let app = uninstaller.chosenApp {
                let isForeign = uninstaller.isForeign
                return [Action(id: "storage.uninstall", symbol: isForeign ? "arrow.up.forward" : "trash", label: isForeign ? "Show \(app.name) in the Finder" : "Uninstall \(app.name)", role: .primary,
                               isEnabled: !uninstaller.isLookingForLeftovers && bin.work == nil) { [uninstaller] in uninstaller.uninstall() }]
            }
            if let app = uninstaller.farewell?.app, bin.outcome == nil {
                return [Action(id: "storage.clear", symbol: "trash", label: "Clean up what \(app.name) left", role: .primary) { [uninstaller] in uninstaller.clearUp() }]
            }
            return putBack.map { [$0] } ?? []
        }
    }

    /// While it is on show what went to the Trash, every page offers the way back. Freeing the
    /// room is left to the page: whoever just pressed Return to clean may press it once too often.
    private var putBack: Action? {
        guard bin.work == nil, bin.outcome?.thrown.isEmpty == false else { return nil }
        return Action(id: "storage.back", symbol: "arrow.uturn.backward", label: "Put it back", role: .secondary) { [bin] in bin.putBack() }
    }

    private var cleanActions: [Action] {
        let isAllDone = sweep.stage == .found && sweep.bytes() == 0
        let again = Action(id: "storage.scan", symbol: "arrow.clockwise", label: "Scan again", role: isAllDone ? .primary : .leading) { [sweep] in sweep.start() }
        if isAllDone { return [again] }
        switch sweep.stage {
        case .idle: return [Action(id: "storage.scan", symbol: "magnifyingglass", label: "Scan", role: .primary) { [sweep] in sweep.start() }]
        case .scanning: return [Action(id: "storage.stop", symbol: "stop.fill", label: "Stop", role: .primary) { [sweep] in sweep.stop() }]
        case .cleaning: return [Action(id: "storage.stop", symbol: "stop.fill", label: "Stop", role: .primary) { [bin] in bin.stop() }]
        case .done:
            return [again] + (putBack.map { [$0] } ?? [])
        case .found:
            let shelf = sweep.shelf, bytes = sweep.selection(on: shelf).total
            return [again, Action(id: "storage.clean", symbol: "sparkles", label: sweep.isArmed ? "Press again to clean" : "Clean \(Bytes.text(bytes))", role: .primary, isEnabled: bytes > 0) { [sweep] in
                sweep.clean(shelf)
            }]
        }
    }

    private var spaceActions: [Action] {
        if atlas.isLooking { return [Action(id: "storage.halt", symbol: "stop.fill", label: "Stop looking", role: .primary) { [atlas] in atlas.stop() }] }
        let role: Action.Role = atlas.pickedNode == nil ? .primary : .leading, place = atlas.map?.location ?? ground.world.home
        let look = Action(id: "storage.look", symbol: atlas.map == nil ? "magnifyingglass" : "arrow.clockwise", label: atlas.map == nil ? "Look at your home folder" : "Look again", role: role) { [atlas] in
            atlas.look(at: place)
        }
        // With a line picked, Return goes into it and ⌘Return shows it in the Finder; looking again moves aside.
        guard let node = atlas.pickedNode else { return [look] + (putBack.map { [$0] } ?? []) }
        return [look, Action(id: "storage.reveal", symbol: "folder", label: "Show \(node.name) in the Finder", role: .secondary) { [atlas] in atlas.reveal(node) },
                Action(id: "storage.enter", symbol: "arrow.down.right", label: "Open \(node.name)", role: .primary, isEnabled: atlas.canEnter(node)) { [atlas] in atlas.enter(node) }]
    }

    public func handle(_ key: Key) -> Bool {
        guard ground.isWholeDiskOpen else { return false }
        switch (area, key) {
        case (.clean, .escape):
            guard sweep.shelf != nil else { return false }
            sweep.close()
        case (.space, .escape):
            // First the pick, then one folder up at a time, like the way in.
            if atlas.picked != nil { atlas.pick(nil) } else if atlas.trail.count > 1 { atlas.leave(to: atlas.trail.count - 2) } else { return false }
        case (.space, .down), (.space, .up):
            guard atlas.shown?.children.isEmpty == false, !atlas.isLooking else { return false }
            atlas.pick(key == .down(extending: false) || key == .down(extending: true) ? 1 : -1)
        case (.apps, .escape):
            guard uninstaller.chosen != nil else { return false }
            uninstaller.choose(nil)
        case (.apps, .down), (.apps, .up):
            let apps = uninstaller.listed
            guard !apps.isEmpty else { return false }
            let index = apps.firstIndex { $0.id == uninstaller.chosen }
            let next: Int = switch (key, index) {
            case (.down, let index?): min(index + 1, apps.count - 1)
            case (.up, let index?): max(index - 1, 0)
            case (.down, nil): 0
            default: apps.count - 1
            }
            if apps[next].id != uninstaller.chosen { uninstaller.choose(apps[next]) }
        default:
            return false
        }
        return true
    }

    public func view() -> AnyView {
        AnyView(StorageView(model: self))
    }

    // MARK: Palette

    /// Somebody types into the palette: the apps are read, so that one can be found by its name.
    public func seek(_ query: String?) {
        if query?.isEmpty == false { uninstaller.list(isPage: false) }
    }

    public func commands(matching query: String) -> [Command] {
        let commands = [
            Command(id: "storage.scan", title: "Scan this Mac for what can go", detail: "Changes nothing", icon: .symbol("sparkles"), opensModule: true) { [weak self] in
                self?.visit("clean")
                self?.sweep.start()
            },
            Command(id: "storage.look", title: "See where the disk space went", icon: .symbol("internaldrive"), opensModule: true) { [weak self] in
                guard let self else { return }
                visit("space")
                atlas.look(at: ground.world.home)
            },
        ]
        guard !query.isEmpty else { return commands }
        // What the last scan found, by its name, and every app that can go.
        let shelves = Shelf.allCases.filter { sweep.bytes(on: $0) > 0 }.map { shelf in
            Command(id: "storage.shelf.\(shelf.id)", title: "Show \(shelf.title.prefix(1).lowercased() + shelf.title.dropFirst())", detail: Bytes.text(sweep.bytes(on: shelf)), icon: .symbol(shelf.symbol),
                    opensModule: true) { [weak self] in
                self?.visit("clean")
                self?.sweep.open(shelf)
            }
        }
        return commands + shelves + uninstaller.apps.map { app in
            Command(id: "storage.app.\(app.identifier)", title: "Uninstall \(app.name)", detail: "Shows what goes first", icon: .file(app.url.path), opensModule: true) { [weak self] in
                self?.visit("apps" + app.url.path)
            }
        }
    }
}
