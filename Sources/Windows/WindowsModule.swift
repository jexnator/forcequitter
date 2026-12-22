import DesignKit
import ModuleKit
import SwiftUI
import WindowsCore

/// Windows: arrangements kept under a name for each desk setup, and a place for every window.
public enum WindowsModule {
    public static let manifest = ModuleManifest(
        id: "windows", title: "Windows", symbol: "rectangle.3.group",
        summary: "Window profiles and places by key"
    ) { WindowsModel(context: $0) }
}

extension WindowsModel: ForcequitterModule {
    public var headline: Headline {
        guard isAllowed else {
            return Headline(title: "macOS keeps the windows to itself.", detail: "Moving them needs the Accessibility permission.", isAlert: true,
                            offer: .init("Allow") { [weak self] in self?.askForAccess() })
        }
        if let profile = profiles.first(where: isWaitingForKeys) {
            return Headline(title: "Press the keys for \(profile.name).", detail: "With ⌘, ⌥ or ⌃ among them. Esc leaves it as it is.")
        }
        if let notice { return notice }
        switch area {
        case .profiles:
            if let profile = profiles.first(where: { $0.id == renaming }) {
                return Headline(title: "What do you call it?", detail: "↩ keeps the name, Esc leaves \(profile.name) as it is.")
            }
            guard !profiles.isEmpty else { return Headline(title: "Keep your windows as they are.", detail: "One press brings them back, apps and all.") }
            // A profile that is picked takes the headline: what it holds, and for which desk.
            if let profile = profiles.first(where: { $0.id == picked }), let (variant, isExact) = profile.variant(for: setup) {
                return Headline(title: profile.name, detail: Self.contents(variant.placements) + (isExact ? ", saved for this desk." : ", by proportion: saved on \(variant.setup)."))
            }
            return Headline(title: profiles.count == 1 ? "1 profile for your windows." : "\(profiles.count) profiles for your windows.", detail: "This desk: \(setup.title).")
        case .places:
            guard let window = target else {
                return Headline(title: "No window in front.", detail: "A place is for the window you look at. Profiles hold the windows of every desktop.")
            }
            let place = [window.title.isEmpty ? nil : window.title, setup.desk(for: window.frame)?.name].compactMap { $0 }.joined(separator: " · ")
            return Headline(title: selection == nil ? "\(window.appName) is in front." : window.appName, detail: place)
        }
    }

    public var scopes: [Scope] {
        Area.allCases.map { Scope(id: $0.rawValue, title: $0.title) }
    }

    public var scope: Scope.ID {
        get { area.rawValue }
        set { area = Area(rawValue: newValue) ?? .profiles }
    }

    /// The text field takes a name on the page of the profiles, and nothing on the other one.
    public var isSearchable: Bool { area == .profiles }

    public var query: String {
        get { draft }
        set { draft = newValue }
    }

    public var prompt: String {
        profiles.first { $0.id == renaming }.map { "A new name for \($0.name)" } ?? "A name for the windows as they are"
    }

    public var actions: [Action] {
        guard area == .profiles else { return [] }
        if renaming != nil {
            return [Action(id: "windows.name", symbol: "checkmark", label: "Keep the name", role: .primary) { [weak self] in self?.keepName() }]
        }
        let name = draft.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty {
            let taken = profiles.first { Self.isSame($0.name, name) }
            return [Action(id: "windows.keep", symbol: taken == nil ? "plus" : "arrow.triangle.2.circlepath",
                           label: taken.map { "Take the windows as they are for \($0.name)" } ?? "Keep the windows as \(name)", role: .primary,
                           isEnabled: isAllowed && !isCapturing) { [weak self] in
                    self?.keep(as: name)
                }]
        }
        if let profile = profiles.first(where: { $0.id == picked }) {
            return [arranging == profile.id
                ? Action(id: "windows.stop", symbol: "stop.fill", label: "Stop waiting for the windows of \(profile.name)", role: .primary) { [weak self] in self?.stopArranging() }
                : Action(id: "windows.arrange", symbol: "play.fill", label: "Put \(profile.name) in place", role: .primary) { [weak self] in self?.arrange(profile) }]
        }
        return [Action(id: "windows.keep", symbol: "plus", label: "Keep the windows as they are", role: .primary, isEnabled: isAllowed && !isCapturing) { [weak self] in
            self?.keepNow()
        }]
    }

    public var states: [ActiveState] {
        guard isFollowing, let profile = profiles.first(where: { $0.id == arranging }) else { return [] }
        return [ActiveState(id: "windows.following", symbol: "rectangle.3.group",
                            title: reachesEveryDesktop ? "\(profile.name) waits for its windows" : "\(profile.name) follows you across desktops") { [weak self] in self?.stopArranging() }]
    }

    public func handle(_ key: Key) -> Bool {
        switch (area, key) {
        case (.profiles, .escape):
            // One layer at a time: the name that is being typed, then the row that is open.
            if renaming != nil { stopRenaming() } else if picked != nil { pickProfile(picked) } else { return false }
        case (.places, .escape):
            guard selected != nil else { return false }
            pick(selected)
        case (.profiles, .down), (.profiles, .up):
            guard renaming == nil, let next = Self.step(key, from: profiles.firstIndex { $0.id == picked }, count: profiles.count) else { return false }
            if profiles[next].id != picked { pickProfile(profiles[next].id) }
        case (.places, .down), (.places, .up):
            guard let next = Self.step(key, from: windows.firstIndex { $0.ticket == selected }, count: windows.count) else { return false }
            if windows[next].ticket != selected { pick(windows[next].ticket) }
        case (_, .selectAll):
            return false
        }
        return true
    }

    /// The row an arrow key leads to: the next or the one before, the first or the last from nowhere.
    private static func step(_ key: Key, from index: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        switch (key, index) {
        case (.down, let index?): return min(index + 1, count - 1)
        case (.up, let index?): return max(index - 1, 0)
        case (.down, nil): return 0
        default: return count - 1
        }
    }

    public func view() -> AnyView {
        AnyView(WindowsView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        var commands = profiles.map { profile in
            Command(id: "windows.profile.\(profile.id.uuidString)", title: "Arrange: \(profile.name)", detail: Self.contents(picture(of: profile).placements),
                    icon: .symbol("rectangle.3.group")) { [weak self] in self?.arrange(profile) }
        }
        if canTakeBack {
            commands.append(Command(id: "windows.undo", title: "Put the windows back", detail: "As they were before the last profile", icon: .symbol("arrow.uturn.backward")) { [weak self] in
                self?.takeBack()
            })
        }
        // Only worth offering while somebody types: fifteen places would bury the rest.
        guard !query.isEmpty else { return commands }
        commands += Tile.allCases.map { tile in
            Command(id: "windows.\(tile.rawValue)", title: "Window: \(tile.title.lowercased())", icon: tile.icon) { [weak self] in self?.sendFront(to: .tile(tile)) }
        }
        commands.append(Command(id: "windows.next", title: "Window: to the next display", icon: .symbol("arrow.right.to.line")) { [weak self] in self?.sendFront(to: .display(1)) })
        commands.append(Command(id: "windows.back", title: "Window: back where it was", icon: .symbol("arrow.uturn.backward")) { [weak self] in self?.takeBackFront() })
        return commands
    }
}
