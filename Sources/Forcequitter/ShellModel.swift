import AppKit
import ModuleKit
import Observation

/// State of the panel around the modules: what covers them, what the palette lists, and the few
/// things that belong to the app as a whole.
@MainActor
@Observable
final class ShellModel {
    /// What a `forcequitter://` link asks for: `show`, `show/<module>`, `modules`, `palette`, `hide`.
    /// Links only ever lead somewhere. Nothing a link can name ends a program or changes a
    /// setting, because any web page can open one.
    enum Link: Equatable {
        case show(ModuleID?), modules, palette, hide

        init?(_ url: URL) {
            guard url.scheme == "forcequitter" else { return nil }
            switch url.host() {
            case "show": self = .show(url.pathComponents.dropFirst().first.map(ModuleID.init(rawValue:)))
            case "modules": self = .modules
            case "palette": self = .palette
            case "hide": self = .hide
            default: return nil
            }
        }
    }

    /// What lies over the module on screen.
    enum Overlay {
        /// The list of modules with their switches, and the app's own settings.
        case modules
        /// Commands of every switched-on module, found by typing.
        case palette
    }

    let registry: Registry
    let host: ModuleHost
    private(set) var overlay: Overlay? {
        didSet { sync() }
    }
    /// What was typed while the palette or the list of modules is up.
    private(set) var search = ""
    /// Index of the palette row that Return runs.
    private(set) var highlighted = 0
    /// Something the shell itself has to say; takes the place of the module's headline for a moment.
    private(set) var notice: Headline?

    /// Closes the panel. Set by the menu bar controller.
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private let pulse: Pulse
    @ObservationIgnored private let userName: String?
    @ObservationIgnored private var stopRefreshing: (@MainActor () -> Void)?
    @ObservationIgnored private var noticeExpiry: DispatchWorkItem?

    init(registry: Registry, host: ModuleHost, pulse: Pulse, userName: String? = NSFullUserName().split(separator: " ").first.map(String.init)) {
        self.registry = registry
        self.host = host
        self.pulse = pulse
        self.userName = userName
    }

    /// Undoes everything Forcequitter changed on this Mac: `Forcequitter --reset`, used by `make uninstall`.
    static func reset(_ manifests: [ModuleManifest]) {
        // Modules first: some of them need the helper to put things back.
        manifests.forEach { $0.reset() }
        _ = RootAccess.disable()
        try? ModuleHost().setLaunchesAtLogin(false)
    }

    // MARK: Panel

    func panelDidOpen() {
        host.refresh()
        isOpen = true
        if registry.current == nil { overlay = .modules } else { sync() }
        // An approval in System Settings arrives behind our back; look again while the panel is up.
        stopRefreshing = pulse.every(2) { [host] in host.refresh() }
    }

    func panelDidClose() {
        stopRefreshing?()
        stopRefreshing = nil
        noticeExpiry?.cancel()
        notice = nil
        isOpen = false
        overlay = nil
        search = ""
        sync()
    }

    /// Tells the registry what can be seen: a covered module keeps its state, but its clocks pause.
    private func sync() {
        registry.panel(isOpen: isOpen, isCovered: overlay != nil)
    }

    /// Brings a module on screen.
    func open(_ id: ModuleID) {
        overlay = nil
        search = ""
        registry.show(id)
    }

    func toggleModules() {
        // With nothing switched on there is nothing to return to.
        overlay = overlay == .modules && registry.current != nil ? nil : .modules
        search = ""
    }

    func togglePalette() {
        overlay = overlay == .palette && registry.current != nil ? nil : .palette
        search = ""
        highlighted = 0
    }

    // MARK: What the panel shows

    var headline: Headline {
        if let notice { return notice }
        switch overlay {
        case .modules:
            return Headline(title: "Modules", detail: "What is off costs nothing: no timer, no observer, no memory.")
        case .palette:
            return Headline(title: userName.map { "What now, \($0)?" } ?? "What now?",
                            detail: commands.isEmpty ? "No command matches “\(search)”." : "↩ runs the highlighted command.")
        case nil:
            return registry.current?.headline ?? Headline(title: "Nothing is switched on.")
        }
    }

    /// What the composer edits: the search of the module on screen, or the palette's query.
    var text: String {
        get { overlay == nil ? registry.current?.query ?? "" : search }
        set {
            if overlay == nil, let module = registry.current {
                module.query = newValue
            } else {
                guard newValue != search else { return }
                search = newValue
                highlighted = 0
                // Typing over the list of modules searches it, and everything else with it.
                if !newValue.isEmpty { overlay = .palette }
            }
        }
    }

    var prompt: String {
        switch overlay {
        case .modules: "Search modules and settings"
        case .palette: "Run a command"
        case nil: registry.current?.prompt ?? "Search"
        }
    }

    /// What the palette lists for the current query, best match first.
    var commands: [Command] {
        let fromModules = registry.commands(matching: search).map { manifest, command in
            Command(id: command.id, title: command.title, detail: [manifest.title, command.detail].compactMap { $0 }.joined(separator: " · "),
                    icon: command.icon) { [weak self] in
                if command.opensModule { self?.registry.show(manifest.id) }
                command.run()
            }
        }
        return Command.ranked(fromModules + ownCommands, for: search)
    }

    private var ownCommands: [Command] {
        var commands: [Command] = []
        if !registry.states.isEmpty {
            commands.append(Command(id: "shell.revert", title: "Everything back to macOS", detail: "Stops everything that is active",
                                    icon: .symbol("arrow.uturn.backward")) { [registry] in registry.revertAll() })
        }
        for manifest in registry.manifests {
            let isOn = registry.enabled.contains(manifest.id)
            if !isOn, case .unavailable = registry.availability(of: manifest.id) { continue }
            commands.append(Command(id: "shell.module.\(manifest.id.rawValue)", title: "Turn \(isOn ? "off" : "on") \(manifest.title)", detail: "Modules",
                                    icon: .symbol(manifest.symbol)) { [weak self] in self?.setEnabled(manifest.id, !isOn) })
        }
        commands.append(Command(id: "shell.modules", title: "Modules and settings", detail: "Forcequitter", icon: .symbol("switch.2")) { [weak self] in
            self?.overlay = .modules
        })
        if host.root != .unavailable {
            commands.append(Command(id: "shell.root", title: host.root == .on ? "Turn off root access" : "Turn on root access…", detail: "Forcequitter",
                                    icon: .symbol(host.root == .on ? "lock.open.fill" : "lock.fill")) { [weak self] in self?.switchRoot() })
        }
        commands.append(Command(id: "shell.login", title: host.launchesAtLogin ? "Stop launching at login" : "Launch at login", detail: "Forcequitter",
                                icon: .symbol("power")) { [weak self] in self?.toggleLaunchAtLogin() })
        commands.append(Command(id: "shell.quit", title: "Quit Forcequitter", detail: "Forcequitter", icon: .symbol("xmark")) { NSApp.terminate(nil) })
        return commands
    }

    func run(_ command: Command) {
        // Closed first, so a command may put up an overlay of its own.
        overlay = registry.current == nil ? .modules : nil
        search = ""
        command.run()
    }

    func setEnabled(_ id: ModuleID, _ isOn: Bool) {
        registry.setEnabled(id, isOn)
        if registry.current == nil { overlay = .modules }
    }

    // MARK: Keyboard

    /// Keyboard control of the panel. Returns false for keys that belong to the text field.
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        let command = flags.contains(.command), shift = flags.contains(.shift)
        let module = overlay == nil ? registry.current : nil
        switch event.keyCode {
        case 125, 126:
            let step = event.keyCode == 125 ? 1 : -1
            if overlay == .palette {
                highlighted = min(max(highlighted + step, 0), max(commands.count - 1, 0))
            } else if let module {
                _ = module.handle(step > 0 ? .down(extending: shift) : .up(extending: shift))
            } else {
                return false
            }
        case 36, 76:
            if overlay == .palette {
                let commands = self.commands
                if commands.indices.contains(highlighted) { run(commands[highlighted]) }
            } else if let module {
                // Return hits the primary button, ⌘Return the one next to it.
                let role = command ? Action.Role.secondary : .primary
                if let action = module.actions.first(where: { $0.role == role }), action.isEnabled { action.run() }
            } else {
                return false
            }
        case 53:
            escape()
        case 48 where flags.contains(.control):
            guard let module else { return false }
            cycleScope(of: module, by: shift ? -1 : 1)
        default:
            guard command, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
            switch key {
            case "k": togglePalette()
            case ",": toggleModules()
            case "q": NSApp.terminate(nil)
            case "a":
                // In the palette ⌘A selects the typed text, as in any text field.
                guard let module else { return false }
                return module.handle(.selectAll)
            default:
                guard let number = Int(key), registry.dock.indices.contains(number - 1) else { return false }
                open(registry.dock[number - 1].id)
            }
        }
        return true
    }

    /// Escape peels off one layer at a time, and closes the panel once nothing is left.
    private func escape() {
        switch overlay {
        case .palette where !search.isEmpty:
            search = ""
            highlighted = 0
        case .palette, .modules:
            if registry.current == nil { close() } else { overlay = nil }
        case nil:
            if registry.current?.handle(.escape) != true { close() }
        }
    }

    private func cycleScope(of module: any ForcequitterModule, by step: Int) {
        let scopes = module.scopes
        guard scopes.count > 1, let index = scopes.firstIndex(where: { $0.id == module.scope }) else { return }
        module.scope = scopes[(index + step + scopes.count) % scopes.count].id
    }

    // MARK: The app's own settings

    /// The lock in the header: explains the state, and turns root access on if it is off.
    func rootPressed() {
        if host.root == .on {
            show(Headline(title: "Root access is on.", detail: "Turn it off under Modules and settings."))
        } else {
            switchRoot()
        }
    }

    func switchRoot() {
        switch host.root {
        case .unavailable:
            show(Headline(title: "This build has no root access.", detail: "Sign it with a developer certificate, see the README.", isAlert: true))
        case .on:
            host.setRoot(false)
            show(Headline(title: "Root access is off."))
        case .off, .needsApproval:
            host.setRoot(true)
            if host.root == .on {
                show(Headline(title: "Root access is on."))
            } else {
                // Only the user can approve a root helper; macOS asks for Touch ID or the password there.
                RootAccess.openSettings()
            }
        }
    }

    func toggleLaunchAtLogin() {
        do {
            try host.setLaunchesAtLogin(!host.launchesAtLogin)
        } catch {
            show(Headline(title: "Launch at Login failed.", detail: error.localizedDescription, isAlert: true))
        }
    }

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeExpiry?.cancel()
        let expiry = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.notice = nil }
        }
        noticeExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + (notice.isAlert ? 8 : 5), execute: expiry)
    }
}
