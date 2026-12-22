import AppKit
import ForcequitterKit
import DesignKit
import ModuleKit
import Observation

/// State of the panel around the modules: what covers them, what the palette lists, and the few
/// things that belong to the app as a whole.
@MainActor
@Observable
final class ShellModel {
    /// What a `forcequitter://` link asks for: `show`, `show/<module>`, `show/<module>/<place>`,
    /// `modules`, `palette`, `hide`. Links only ever lead somewhere. Nothing a link can name ends
    /// a program or changes a setting, because any web page can open one.
    enum Link: Equatable {
        case show(ModuleID?, at: String? = nil), modules, shortcuts, palette, hide

        init?(_ url: URL) {
            guard url.scheme == "forcequitter" else { return nil }
            switch url.host() {
            case "show":
                let path = url.pathComponents.dropFirst()
                self = .show(path.first.map(ModuleID.init(rawValue:)), at: path.dropFirst().first)
            case "modules": self = .modules
            case "shortcuts": self = .shortcuts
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
        /// Every shortcut that works in all apps, and the way to give each one other keys.
        case shortcuts
        /// Commands of every switched-on module, found by typing.
        case palette
    }

    let registry: Registry
    let host: ModuleHost
    /// The controls on screen that the arrow keys walk through.
    let keys = KeyFocus()
    private(set) var overlay: Overlay? {
        didSet {
            sync()
            // Something else is on screen now: the keys start on it anew.
            keys.clear()
            if overlay != .modules { isNew = false }
            // Modules that look things up for the palette start with it and stop with it.
            if overlay == .palette { registry.seek(search) } else if oldValue == .palette { registry.seek(nil) }
        }
    }
    /// The app was started for the very first time, and the list of modules is its welcome.
    private(set) var isNew = false
    /// What was typed while the palette or the list of modules is up.
    private(set) var search = ""
    /// Index of the palette row that Return runs.
    private(set) var highlighted = 0
    /// The button of the composer that the pointer is on.
    var pointed: String?
    /// Something the shell itself has to say; takes the place of the module's headline for a moment.
    private(set) var notice: Headline?
    /// The name of the shell's own shortcut in the list of shortcuts, and of the shell as the one who offers it.
    static let paletteShortcut = "shell.palette", name = "Forcequitter"

    /// Closes the panel. Set by the menu bar controller.
    @ObservationIgnored var close: () -> Void = {}
    /// Shows a headline below the status item, for as long as there is no header to show it in.
    /// Set by the menu bar controller.
    @ObservationIgnored var toast: (Headline) -> Void = { _ in }
    /// Where versions before the list of shortcuts kept the one shortcut there was.
    @ObservationIgnored private let oldShortcut: Store<Shortcut>
    @ObservationIgnored private var isOpen = false
    /// The list of shortcuts was opened from the list of modules, and goes back there.
    @ObservationIgnored private var isBackToModules = false
    @ObservationIgnored private let pulse: Pulse
    @ObservationIgnored private let userName: String?
    @ObservationIgnored private var stopRefreshing: (@MainActor () -> Void)?
    @ObservationIgnored private var noticeExpiry: DispatchWorkItem?
    /// How often each command was run. The ones used most come first among equal matches.
    @ObservationIgnored private var uses: [String: Int]
    @ObservationIgnored private let usesStore: Store<[String: Int]>

    init(registry: Registry, host: ModuleHost, pulse: Pulse, directory: URL = Files.home,
         userName: String? = NSFullUserName().split(separator: " ").first.map(String.init)) {
        self.registry = registry
        self.host = host
        self.pulse = pulse
        self.userName = userName
        usesStore = Store(file: directory.appending(path: "palette.json"))
        uses = usesStore.load() ?? [:]
        oldShortcut = Store(file: directory.appending(path: "shortcut.json"))
        host.onAnnounce = { [weak self] in self?.show($0) }
        host.onShortcuts = { [weak self] in self?.openShortcuts() }
        host.onUnlock = { [weak self] in if self?.host.root != .on { self?.switchRoot() } }
        host.onWay = { [weak self] id, place in
            guard let self, registry.dock.contains(where: { $0.id == id }) else { return nil }
            return { [weak self] in self?.open(id, at: place) }
        }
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
        host.shortcuts.record(nil)
        keys.clear()
        isOpen = false
        overlay = nil
        search = ""
        sync()
    }

    /// Tells the registry what can be seen: a covered module keeps its state, but its clocks pause.
    private func sync() {
        registry.panel(isOpen: isOpen, isCovered: overlay != nil)
    }

    /// No display is on, or one is on again. While none is, the clock of the modules rests.
    func rest(_ isResting: Bool) {
        pulse.isResting = isResting
    }

    /// Brings a module on screen.
    /// - Parameter place: What to show there, in words the module understands.
    func open(_ id: ModuleID, at place: String? = nil) {
        overlay = nil
        search = ""
        registry.show(id)
        if let place { registry.module(id)?.visit(place) }
    }

    /// The first thing anybody sees: all there is, to choose from.
    func welcome() {
        overlay = .modules
        isNew = true
    }

    func toggleModules() {
        // With nothing switched on there is nothing to return to.
        overlay = overlay == .modules && registry.current != nil ? nil : .modules
        search = ""
    }

    /// Brings up the list of shortcuts, and remembers what to go back to.
    func openShortcuts() {
        guard overlay != .shortcuts else { return }
        isBackToModules = overlay == .modules
        overlay = .shortcuts
        search = ""
    }

    /// Back from the list of shortcuts to where it was opened from.
    func closeShortcuts() {
        host.shortcuts.record(nil)
        overlay = isBackToModules || registry.current == nil ? .modules : nil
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
        case .modules where isNew:
            return Headline(title: userName.map { "Welcome, \($0)." } ?? "Welcome.", detail: "Switch on what you need. What is off costs nothing.")
        case .modules:
            return Headline(title: "Modules", detail: "What is off costs nothing: no timer, no observer, no memory.")
        case .shortcuts:
            return host.shortcuts.recording == nil ? Headline(title: "Shortcuts", detail: "They work in every app, also while the panel is closed.")
                : Headline(title: "Press the keys now.", detail: "With ⌘, ⌥ or ⌃ among them. Esc leaves it as it is.")
        case .palette:
            // Before anything is typed: what the palette understands, by example.
            let examples = registry.examples.prefix(3).map { "“\($0)”" }
            let hint = examples.isEmpty || !search.isEmpty ? "↩ runs the highlighted command."
                : "Try " + examples.formatted(.list(type: .or).locale(Locale(identifier: "en_US"))) + "."
            return Headline(title: userName.map { "What now, \($0)?" } ?? "What now?", detail: commands.isEmpty ? "No match for “\(search)”." : hint)
        case nil:
            return registry.current?.headline ?? Headline(title: "Nothing is switched on.")
        }
    }

    /// What the composer edits: the search of the module on screen, or the palette's query.
    var text: String {
        get { overlay == nil ? registry.current?.query ?? "" : search }
        set {
            if overlay == nil, let module = registry.current, module.isSearchable {
                module.query = newValue
            } else {
                guard newValue != search else { return }
                search = newValue
                highlighted = 0
                // Typing over the list of modules or shortcuts searches everything there is.
                if !newValue.isEmpty, overlay != .palette { overlay = .palette } else if overlay == .palette { registry.seek(newValue) }
            }
        }
    }

    /// The buttons in the composer: those of the module on screen.
    var actions: [Action] { overlay == nil ? registry.current?.actions ?? [] : [] }

    /// What a button of the composer does, and the key that does the same.
    func label(of action: Action) -> String {
        switch action.role {
        case .primary: "\(action.label) (↩)"
        case .secondary: "\(action.label) (⌘↩)"
        case .leading: action.label
        }
    }

    static let paletteLabel = "Commands of all modules (⌘K)"

    /// What the empty text field says: what the button under the pointer does, or else what to type.
    var prompt: String {
        if pointed == Self.paletteShortcut { return Self.paletteLabel }
        if let pointed, let action = actions.first(where: { $0.id == pointed }) { return label(of: action) }
        return switch overlay {
        case .modules: "Search modules and settings"
        case .shortcuts, .palette: registry.palettePrompt ?? "Run a command"
        case nil: registry.current.map { $0.isSearchable ? $0.prompt : registry.palettePrompt ?? "Run a command" } ?? "Search"
        }
    }

    /// What the palette lists for the current query, best match first.
    var commands: [Command] {
        let fromModules = registry.commands(matching: search).map { manifest, command in
            // What lives in the palette is no place of its own that a command would lead to.
            Command(id: command.id, title: command.title, detail: [manifest.placement == .dock ? manifest.title : nil, command.detail].compactMap { $0 }.joined(separator: " · "),
                    icon: command.icon, isAnswer: command.isAnswer) { [weak self] in
                if command.opensModule { self?.registry.show(manifest.id) }
                command.run()
            }
        }
        return Command.ranked(fromModules + ownCommands, for: search, uses: uses)
    }

    /// The rest of the highlighted command's name, if what was typed is the beginning of it.
    /// Shown faintly after the text; Tab takes it over.
    var completion: String? {
        guard overlay == .palette, !search.isEmpty else { return nil }
        let commands = self.commands
        guard commands.indices.contains(highlighted) else { return nil }
        let title = commands[highlighted].title
        guard !commands[highlighted].isAnswer, title.count > search.count, title.lowercased().hasPrefix(search.lowercased()) else { return nil }
        return String(title.dropFirst(search.count))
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
        commands.append(Command(id: "shell.shortcuts", title: "Shortcuts", detail: "Forcequitter · Keys that work in every app", icon: .symbol("command")) { [weak self] in
            self?.openShortcuts()
        })
        if host.root != .unavailable {
            commands.append(Command(id: "shell.root", title: host.root == .on ? "Turn off root access" : "Turn on root access…", detail: "Forcequitter",
                                    icon: .symbol(host.root == .on ? "lock.open.fill" : "lock.fill")) { [weak self] in self?.switchRoot() })
        }
        commands.append(Command(id: "shell.login", title: host.launchesAtLogin ? "Stop launching at login" : "Launch at login", detail: "Forcequitter",
                                icon: .symbol("power")) { [weak self] in self?.toggleLaunchAtLogin() })
        commands.append(Command(id: "shell.quit", title: "Quit Forcequitter", detail: "Forcequitter", icon: .symbol("xmark")) { NSApplication.quit() })
        return commands
    }

    func run(_ command: Command) {
        // An answer is made anew for every query; counting it would only fill the file.
        if !command.isAnswer {
            uses[command.id, default: 0] += 1
            // Paths that were opened once long ago must not pile up for ever.
            if uses.count > 400 { uses = Dictionary(uniqueKeysWithValues: uses.sorted { $0.value > $1.value }.prefix(300).map { ($0.key, $0.value) }) }
            try? usesStore.save(uses)
        }
        // Closed first, so a command may put up an overlay of its own.
        overlay = registry.current == nil ? .modules : nil
        search = ""
        command.run()
    }

    func setEnabled(_ id: ModuleID, _ isOn: Bool) {
        registry.setEnabled(id, isOn)
        if registry.current == nil { overlay = .modules }
    }

    // MARK: Shortcuts

    /// A shortcut that was set before there was a list of them moves into the list, once.
    func adoptOldShortcut() {
        guard let old = oldShortcut.load() else { return }
        if host.shortcuts.label(Self.paletteShortcut) == nil { host.shortcuts.set(old, for: Self.paletteShortcut) }
        try? FileManager.default.removeItem(at: oldShortcut.file)
    }

    private func record(_ event: NSEvent) {
        // Escape gives up; a key without ⌘, ⌥ or ⌃ is waited out, the user is still reaching for the keys.
        if event.keyCode == 53 { return host.shortcuts.record(nil) }
        guard let pressed = Shortcut(event), let id = host.shortcuts.recording else { return }
        let title = host.shortcuts.entries.first { $0.id == id }?.title ?? ""
        switch host.shortcuts.take(pressed) {
        case nil:
            show(Headline(title: "\(pressed.label) is set.", detail: "\(title), from any app."))
        case .own(let other):
            show(Headline(title: "\(pressed.label) is taken.", detail: "“\(other)” has it. Clear that one first.", isAlert: true))
        case .foreign:
            show(Headline(title: "\(pressed.label) is taken.", detail: "macOS or another app keeps that shortcut. Try another one.", isAlert: true))
        }
    }

    // MARK: Keyboard

    /// Keyboard control of the panel. Returns false for keys that belong to the text field.
    func handle(_ event: NSEvent) -> Bool {
        if host.shortcuts.recording != nil {
            record(event)
            return true
        }
        let flags = event.modifierFlags
        let command = flags.contains(.command), shift = flags.contains(.shift)
        let module = overlay == nil ? registry.current : nil
        switch event.keyCode {
        case 125, 126:
            let step = event.keyCode == 125 ? 1 : -1
            if overlay == .palette {
                highlighted = min(max(highlighted + step, 0), max(commands.count - 1, 0))
            } else if module?.handle(step > 0 ? .down(extending: shift) : .up(extending: shift)) == true {
                // A module with a list of its own walks through that; the keys leave the controls.
                keys.clear()
            } else if !keys.move(step > 0 ? .down : .up), module == nil {
                return false
            }
        case 123, 124:
            // Left and right belong to the text while there is any, and never to the palette.
            guard text.isEmpty, overlay != .palette, !command else { return false }
            let step = event.keyCode == 124 ? 1 : -1
            if keys.isAdjustable {
                keys.adjust(by: step)
            } else if keys.hasFocus {
                keys.move(step > 0 ? .right : .left)
            } else if let module, module.scopes.count > 1 {
                // With the keys on nothing, they turn the pages of the module.
                cycleScope(of: module, by: step, wraps: false)
            } else if !keys.move(step > 0 ? .right : .left) {
                return false
            }
        case 49:
            // Space presses what the keys are on. With text in the field, or the keys on nothing, it is a space.
            guard text.isEmpty, overlay != .palette, keys.activate() else { return false }
        case 36, 76:
            if overlay == .palette {
                let commands = self.commands
                if commands.indices.contains(highlighted) { run(commands[highlighted]) }
            } else if keys.activate() {
                // Return presses the control the keys are on, before it means anything else.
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
        case 48 where overlay == .palette:
            // Tab takes over the name that the faint text after the cursor suggests, spelled as it is.
            let commands = self.commands
            if completion != nil, commands.indices.contains(highlighted) { text = commands[highlighted].title }
        case 48:
            // Everywhere else it goes from one control to the next, whatever the arrows are for.
            keys.step(by: shift ? -1 : 1)
        default:
            guard command, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
            switch key {
            case "k": togglePalette()
            case ",": toggleModules()
            case "/": if overlay == .shortcuts { closeShortcuts() } else { openShortcuts() }
            case "q": NSApplication.quit()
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
        // The keys come off the control they are on before anything closes.
        if keys.hasFocus, overlay != .palette { return keys.clear() }
        switch overlay {
        case .palette where !search.isEmpty:
            search = ""
            highlighted = 0
        case .palette, .modules:
            if registry.current == nil { close() } else { overlay = nil }
        case .shortcuts:
            closeShortcuts()
        case nil:
            if registry.current?.handle(.escape) != true { close() }
        }
    }

    /// - Parameter wraps: Whether the step from the last page leads to the first. A key that is
    ///   held should stop at the end; a shortcut that is pressed again should go round.
    private func cycleScope(of module: any ForcequitterModule, by step: Int, wraps: Bool = true) {
        let scopes = module.scopes
        guard scopes.count > 1, let index = scopes.firstIndex(where: { $0.id == module.scope }) else { return }
        let next = wraps ? (index + step + scopes.count) % scopes.count : min(max(index + step, 0), scopes.count - 1)
        if next != index { module.scope = scopes[next].id }
    }

    // MARK: The app's own settings

    /// The lock in the header and its twin under Modules and settings: one press turns root access
    /// on, the next one turns it off again.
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

    /// Says it where it can be seen.
    func show(_ notice: Headline) {
        guard isOpen else { return toast(notice) }
        self.notice = notice
        noticeExpiry?.cancel()
        let expiry = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.notice = nil }
        }
        noticeExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + notice.time, execute: expiry)
    }
}
