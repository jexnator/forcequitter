import DesignKit
import ModuleKit
import StorageCore
import SwiftUI

/// Storage: where the room on the disk went, what can go without being missed, and apps that
/// go together with what they left behind.
public enum StorageModule {
    public static let manifest = ModuleManifest(
        id: "storage", title: "Storage", symbol: "internaldrive",
        summary: "Disk space, a cleaner, and apps with their leftovers"
    ) { StorageModel(context: $0) }
}

extension StorageModel: ForcequitterModule {
    public var headline: Headline {
        guard isWholeDiskOpen else {
            return Headline(title: "macOS keeps most of the disk to itself.", detail: "One switch opens it: Full Disk Access.", isAlert: true,
                            offer: .init("Open settings") { [weak self] in self?.openSettings() })
        }
        if let notice { return notice }
        switch area {
        case .space: return spaceHeadline
        case .clean: return cleanHeadline
        case .apps: return appsHeadline
        }
    }

    private var room: String {
        volume.map { "\(Bytes.text($0.free)) free of \(Bytes.text($0.total))" } ?? ""
    }

    private var spaceHeadline: Headline {
        if isScanning {
            return Headline(title: "Looking where the room went.", detail: "\(progress.entries.formatted()) files and folders so far" + (progress.place.isEmpty ? "." : ", now in \(progress.place)."))
        }
        guard let folder = shown, let top = trail.first else {
            return Headline(title: room.isEmpty ? "Where did the room go?" : room + ".", detail: "A look shows what takes the rest.")
        }
        guard trail.count > 1, top.bytes > 0 else { return Headline(title: "\(folder.name) takes \(Bytes.text(folder.bytes)).", detail: room.isEmpty ? nil : room + ".") }
        return Headline(title: "\(folder.name) takes \(Bytes.text(folder.bytes)).", detail: "\(Self.percent(folder.bytes, of: top.bytes)) of \(top.name).")
    }

    private var cleanHeadline: Headline {
        guard let piles else {
            return Headline(title: isSurveying ? "Adding up what could go." : "What can go without being missed?", detail: isSurveying ? "Nothing is changed." : "A look adds it up and changes nothing.")
        }
        let total = piles.filter { !$0.source.isShownOnly }.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > 0 else { return Headline(title: "Nothing worth cleaning.", detail: room.isEmpty ? nil : room + ".") }
        if isArmed {
            return Headline(title: "Really clean \(Bytes.text(selectedBytes))?", detail: way == .trash ? "It goes to the Trash. Press again." : "It is gone for good. Press again.", isAlert: true)
        }
        return Headline(title: selectedBytes > 0 ? "\(Bytes.text(selectedBytes)) can go." : "Nothing is ticked.", detail: "Of \(Bytes.text(total)) that come back by themselves when needed.")
    }

    private var appsHeadline: Headline {
        guard let app = chosenApp else {
            return Headline(title: apps.count == 1 ? "1 app can go." : "\(apps.count) apps can go.", detail: "Each with what it left in the Library.")
        }
        if isLookingForLeftovers { return Headline(title: app.name, detail: "Looking for what it left behind.") }
        let bytes = (sizes[app.id] ?? 0) + going.reduce(0) { $0 + $1.bytes }
        if isArmed {
            return Headline(title: "Really remove \(app.name)?", detail: (way == .trash ? "It goes to the Trash" : "It is gone for good") + ", \(Bytes.text(bytes)) in all. Press again.", isAlert: true)
        }
        return Headline(title: app.name, detail: Bytes.text(bytes) + (going.isEmpty ? ", and nothing left behind." : going.count == 1 ? " with 1 leftover." : " with \(going.count) leftovers."))
    }

    static func percent(_ part: Int64, of whole: Int64) -> String {
        guard whole > 0 else { return "0 %" }
        let share = Double(part) / Double(whole) * 100
        return share < 1 ? "Under 1 %" : "\(Int(share.rounded())) %"
    }

    public var scopes: [Scope] {
        Area.allCases.map { Scope(id: $0.rawValue, title: $0.title) }
    }

    public var scope: Scope.ID {
        get { area.rawValue }
        set {
            area = Area(rawValue: newValue) ?? .space
            if area == .apps { listApps() }
        }
    }

    /// The text field searches the apps, and has nothing to search on the other pages.
    public var isSearchable: Bool { area == .apps && isWholeDiskOpen }

    public var query: String {
        get { search }
        set { search = newValue }
    }

    public var prompt: String { "Search apps" }

    public var actions: [Action] {
        guard isWholeDiskOpen else {
            return [Action(id: "storage.access", symbol: "lock.open", label: "Open the settings for Full Disk Access", role: .primary) { [weak self] in self?.openSettings() }]
        }
        switch area {
        case .space:
            if isScanning { return [Action(id: "storage.stop", symbol: "stop.fill", label: "Stop looking", role: .primary) { [weak self] in self?.stopLooking() }] }
            // With a line picked, Return goes into it and ⌘Return shows it in the Finder; looking again moves aside.
            guard let node = pickedNode else { return [lookAction(.primary)] }
            return [lookAction(.leading),
                    Action(id: "storage.reveal", symbol: "folder", label: "Show \(node.name) in the Finder", role: .secondary) { [weak self] in self?.reveal(node) },
                    Action(id: "storage.enter", symbol: "arrow.down.right", label: "Open \(node.name)", role: .primary, isEnabled: node.isFolder && !node.children.isEmpty) { [weak self] in
                        self?.enter(node)
                    }]
        case .clean:
            guard piles != nil else {
                return [Action(id: "storage.survey", symbol: "magnifyingglass", label: "Add up what could go", role: .primary, isEnabled: !isSurveying) { [weak self] in self?.lookForJunk() }]
            }
            return [Action(id: "storage.survey", symbol: "arrow.clockwise", label: "Look again", role: .leading, isEnabled: !isSurveying) { [weak self] in self?.lookForJunk() },
                    Action(id: "storage.clean", symbol: "trash", label: isArmed ? "Press again to clean \(Bytes.text(selectedBytes))" : "Clean \(Bytes.text(selectedBytes))", role: .primary,
                           isEnabled: selectedBytes > 0 && !isSurveying) { [weak self] in self?.clean() }]
        case .apps:
            guard let app = chosenApp else { return [] }
            return [Action(id: "storage.uninstall", symbol: "trash", label: isArmed ? "Press again to remove \(app.name)" : "Remove \(app.name) and what it left behind", role: .primary,
                           isEnabled: !isLookingForLeftovers) { [weak self] in self?.uninstall() }]
        }
    }

    private func lookAction(_ role: Action.Role) -> Action {
        Action(id: "storage.look", symbol: "magnifyingglass", label: map == nil ? "Look at your home folder" : "Look again", role: role) { [weak self] in
            guard let self else { return }
            look(at: map?.location ?? homeFolder)
        }
    }

    public func handle(_ key: Key) -> Bool {
        guard isWholeDiskOpen else { return false }
        switch (area, key) {
        case (.space, .escape):
            // First the pick, then one folder up at a time, like the way in.
            if picked != nil { pick(nil) } else if trail.count > 1 { leave(to: trail.count - 2) } else { return false }
        case (.space, .down), (.space, .up):
            guard shown?.children.isEmpty == false, !isScanning else { return false }
            pick(key == .down(extending: false) || key == .down(extending: true) ? 1 : -1)
        case (.apps, .escape):
            guard chosen != nil else { return false }
            choose(nil)
        case (.apps, .down), (.apps, .up):
            let apps = listed
            guard !apps.isEmpty else { return false }
            let index = apps.firstIndex { $0.id == chosen }
            let next: Int = switch (key, index) {
            case (.down, let index?): min(index + 1, apps.count - 1)
            case (.up, let index?): max(index - 1, 0)
            case (.down, nil): 0
            default: apps.count - 1
            }
            if apps[next].id != chosen { choose(apps[next]) }
        default:
            return false
        }
        return true
    }

    public func view() -> AnyView {
        AnyView(StorageView(model: self))
    }

    /// Somebody types into the palette: the apps are read, so that one can be found by its name.
    public func seek(_ query: String?) {
        if query?.isEmpty == false { listApps(sizes: false) }
    }

    public func commands(matching query: String) -> [Command] {
        var commands = [
            Command(id: "storage.look", title: "See where the disk space went", icon: .symbol("internaldrive"), opensModule: true) { [weak self] in
                guard let self else { return }
                area = .space
                look(at: homeFolder)
            },
            Command(id: "storage.survey", title: "Add up what could be cleaned", detail: "Changes nothing", icon: .symbol("sparkles"), opensModule: true) { [weak self] in
                self?.area = .clean
                self?.lookForJunk()
            },
        ]
        // An app by its name, once somebody types and the list was read.
        guard !query.isEmpty else { return commands }
        commands += apps.map { app in
            Command(id: "storage.app.\(app.identifier)", title: "Uninstall \(app.name)", detail: "Shows what goes first", icon: .file(app.url.path), opensModule: true) { [weak self] in
                self?.area = .apps
                self?.choose(nil)
                self?.choose(app)
            }
        }
        return commands
    }
}
