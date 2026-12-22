import AppKit
import DesignKit
import ModuleKit
import QuartzCore
import SwiftUI

/// Owns the status item and the panel that drops down from it.
///
/// The status item is the kill switch itself: it dips and springs back when pressed, stays lit
/// while the panel is open, flashes whenever a blocked program is stopped, and carries a dot for
/// as long as a module is changing something on the Mac.
@MainActor
final class MenuBarController: NSObject, NSWindowDelegate {
    private let shell: ShellModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    /// Exists only while it is on screen; its view tree is released when it closes.
    private var panel: Panel?
    private let toast = Toast()
    private var closedAt = Date.distantPast
    /// What the status item shows right now, to redraw only when it changes.
    private var shown: (indicators: [Indicator], states: [String], isDark: Bool) = ([], [], true)
    /// The readings as they were last drawn, and how the mark stands: the two parts of the
    /// item's one picture.
    private var strip: NSImage?
    private var mark: (lit: Bool, scale: CGFloat) = (false, 1)
    private var appearance: NSKeyValueObservation?
    private var animation: Timer?

    init(shell: ShellModel) {
        self.shell = shell
        super.init()
        shell.host.onFlash = { [weak self] in self?.flash() }
        shell.host.onReveal = { [weak self] in self?.open() }
        shell.host.onDismiss = { [weak self] in self?.close() }
        shell.close = { [weak self] in self?.close() }
        shell.toast = { [weak self] in self?.say($0) }
        // The shell's own shortcut: it brings up the palette from any app, and puts it away again.
        shell.host.shortcuts.offer(ShellModel.paletteShortcut, "Open the palette", group: ShellModel.name) { [weak self] in
            guard let self else { return }
            if panel != nil, shell.overlay == .palette { close() } else { follow(.palette) }
        }
        shell.adoptOldShortcut()
        // Nobody reads the menu bar while every display is off. macOS says when they go to sleep
        // and wake; an app that is started while they sleep has to ask.
        for (name, isResting) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.shell.rest(isResting) }
            }
        }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { shell.rest(true) }
        showIndicators()
        // A panel that was opened by starting the app again made the app active. It has to go when
        // the app stops being active, even if no other window takes the key status from it.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        guard let button = item.button else { return }
        button.imagePosition = .imageOnly
        // Drawn as it is: a picture that has to be scaled is sampled anew for every menu bar.
        button.imageScaling = .scaleNone
        draw()
        // The picture is drawn in the ink of the menu bar. When the menu bar turns light or
        // dark it is drawn anew at once, instead of with the next reading that moves.
        appearance = button.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.show(self.shown.indicators, self.shown.states)
            }
        }
        button.toolTip = ShellModel.name
        button.target = self
        button.action = #selector(clicked)
        // Like a real switch and like native menus, it acts when pressed, not when released.
        button.sendAction(on: [.leftMouseDown, .rightMouseUp])
    }

    /// Puts the readings the modules ask for to the left of the mark, says whether anything is
    /// active, and follows both as they change.
    private func showIndicators() {
        let (indicators, states) = withObservationTracking {
            (shell.registry.indicators, shell.registry.ongoing.map(\.title))
        } onChange: { [weak self] in
            Task { @MainActor in self?.showIndicators() }
        }
        show(indicators, states)
    }

    /// Draws the item anew if the readings, the dot or the ink of the menu bar changed.
    private func show(_ indicators: [Indicator], _ states: [String]) {
        guard let button = item.button else { return }
        if states != shown.states { button.toolTip = ([ShellModel.name] + states).joined(separator: "\n") }
        // The menu bar is light or dark with the wallpaper behind it, whatever the app looks like.
        let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]).map { $0 == .darkAqua || $0 == .vibrantDark } ?? true
        let before = shown
        shown = (indicators, states, isDark)
        if indicators != before.indicators || isDark != before.isDark {
            strip = StatusStrip.image(indicators, isDark: isDark, scale: button.window?.backingScaleFactor ?? 2)
        } else if states.isEmpty == before.states.isEmpty {
            return
        }
        draw()
        let words = indicators.map(\.text) + states
        button.setAccessibilityValue(words.isEmpty ? nil : words.joined(separator: ", "))
    }

    /// Draws the item. With readings, they and the mark are one picture. AppKit draws a status
    /// item again for the menu bar of every display each time it changes, text and layout
    /// included; a single picture at the sharpness of the screen is the cheapest thing to hand it.
    private func draw() {
        guard let button = item.button else { return }
        let symbol = Mark.statusImage(lit: mark.lit, scale: mark.scale, busyOnDark: shown.states.isEmpty ? nil : shown.isDark)
        guard let strip else {
            item.length = NSStatusItem.squareLength
            return button.image = symbol
        }
        item.length = NSStatusItem.variableLength
        button.image = StatusStrip.joined(strip, with: symbol, isDark: shown.isDark, scale: button.window?.backingScaleFactor ?? 2)
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            // Attached for the duration of one click, so the left button keeps opening the panel.
            item.menu = makeMenu()
            item.button?.performClick(nil)
            item.menu = nil
        } else if panel != nil {
            close()
        } else if Date().timeIntervalSince(closedAt) > 0.25 {
            // A click on the item first takes key status from the panel, which closes it.
            // Without this guard the same click would open it again.
            open()
        }
    }

    /// Plays one press of the switch: the icon dips, overshoots and settles within a third of a second.
    private func press(lit: Bool) {
        animation?.invalidate()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            mark = (lit, 1)
            return draw()
        }
        let start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let time = CACurrentMediaTime() - start
                let isDone = time >= 0.32
                // A damped spring from 78 % back to full size.
                let scale = isDone ? 1 : 1 - 0.22 * exp(-10 * time) * cos(30 * time)
                self.mark = (lit, scale)
                self.draw()
                if isDone { self.animation?.invalidate() }
            }
        }
        // Common modes, so the spring keeps moving while the mouse button is still down.
        RunLoop.main.add(timer, forMode: .common)
        animation = timer
    }

    /// A blocked program was stopped while nobody was looking: light up briefly.
    private func flash() {
        guard panel == nil else { return }
        press(lit: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.panel == nil else { return }
            self.mark = (false, 1)
            self.draw()
        }
    }

    /// Where something hangs below the status item: the middle of its upper edge, and the area it
    /// has to stay in. macOS may not have placed the item (right after launch, behind the notch on
    /// a crowded menu bar, or in full screen); then it is the top right corner.
    private var hook: (spot: CGPoint, area: CGRect)? {
        guard let screen = item.button?.window?.screen ?? NSScreen.main else { return nil }
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 6)
        let anchor = item.button.flatMap { button in
            button.window.map { $0.convertToScreen(button.convert(button.bounds, to: nil)) }
        }.flatMap { $0.midY > screen.frame.maxY - 60 && screen.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) ? $0 : nil }
        return (CGPoint(x: anchor?.midX ?? area.maxX, y: min(area.maxY, (anchor?.minY ?? area.maxY) - 6)), area)
    }

    /// Says something while the panel is closed.
    private func say(_ headline: Headline) {
        guard panel == nil, let hook else { return }
        toast.show(headline, at: hook.spot, in: hook.area)
    }

    func open() {
        guard panel == nil, let hook else { return }
        let area = hook.area, size = CGSize(width: Theme.panelSize.width, height: min(Theme.panelSize.height, area.height))
        let x = min(max(hook.spot.x - size.width / 2, area.minX), area.maxX - size.width)

        let panel = makePanel()
        panel.setFrame(CGRect(x: x, y: hook.spot.y - size.height, width: size.width, height: size.height), display: false)
        self.panel = panel
        shell.panelDidOpen()
        // What was being said goes on in the header.
        if let headline = toast.headline {
            toast.close()
            shell.show(headline)
        }
        panel.makeKeyAndOrderFront(nil)
        press(lit: true)
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    private func close() {
        guard let panel else { return }
        self.panel = nil
        panel.delegate = nil
        panel.orderOut(nil)
        panel.contentView = nil
        // Closing, not just hiding, gives the window back to the window server.
        panel.close()
        animation?.invalidate()
        mark = (false, 1)
        draw()
        closedAt = Date()
        shell.panelDidClose()
        Icons.clear()
    }

    /// Goes where a `forcequitter://` link points.
    func follow(_ link: ShellModel.Link) {
        switch link {
        case .hide:
            close()
        case .show(let module, let place):
            open()
            if let module { shell.open(module, at: place) }
        case .modules:
            open()
            if shell.overlay != .modules { shell.toggleModules() }
        case .shortcuts:
            open()
            shell.openShortcuts()
        case .palette:
            open()
            if shell.overlay != .palette { shell.togglePalette() }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }

    private func makePanel() -> Panel {
        let panel = Panel(contentRect: CGRect(origin: .zero, size: Theme.panelSize),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let host = NSHostingView(rootView: PanelView(shell: shell))
        // The window dictates the size; the content adapts, e.g. on a small display.
        host.sizingOptions = []
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        // No system animation: one that is still running when the panel is let go leaves its
        // window behind on screen, empty and for good.
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.delegate = self
        panel.onKey = { [weak self] event in self?.shell.handle(event) ?? false }
        shell.keys.onReveal = { [weak self] frame in self?.reveal(frame) }
        return panel
    }

    /// Scrolls the list a control is in so that the control can be seen: the arrow keys may go
    /// to one that lies outside of what is shown.
    private func reveal(_ frame: CGRect) {
        guard let content = panel?.contentView else { return }
        // The views count from the top left of the window, the window itself from the bottom left.
        let rect = CGRect(x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width, height: frame.height).insetBy(dx: 0, dy: -12)
        for scroll in Self.scrollViews(in: content) {
            guard let document = scroll.documentView else { continue }
            let local = document.convert(rect, from: nil), shown = scroll.convert(scroll.bounds, to: nil)
            // The list the control belongs to is the one it lies in and stands under.
            guard document.bounds.intersects(local), shown.minX <= rect.midX, rect.midX <= shown.maxX else { continue }
            document.scrollToVisible(local)
            return
        }
    }

    /// The lists in a view, outermost first; what scrolls inside a list is that list's business.
    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap(scrollViews(in:))
    }

    /// The menu behind a right-click on the status item: what is active, each to be ended with a
    /// click, and the settings that should be reachable without opening the panel.
    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let states = shell.registry.states
        if !states.isEmpty {
            menu.addItem(.sectionHeader(title: "Active, a Click Ends It"))
            for state in states { menu.addItem(ActionItem(state.title, isOn: true) { state.end() }) }
            if states.count > 1 { menu.addItem(ActionItem("Everything Back to macOS") { [shell] in shell.registry.revertAll() }) }
            menu.addItem(.separator())
        }
        menu.addItem(ActionItem("Modules and Settings…") { [weak self] in
            self?.open()
            if self?.shell.overlay != .modules { self?.shell.toggleModules() }
        })
        menu.addItem(ActionItem("Launch at Login", isOn: shell.host.launchesAtLogin) { [shell] in shell.toggleLaunchAtLogin() })
        let root = ActionItem(rootTitle) { [shell] in shell.switchRoot() }
        root.isEnabled = shell.host.root != .unavailable
        menu.addItem(root)
        menu.addItem(.separator())
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development build"
        let about = NSMenuItem(title: "\(ShellModel.name) \(version)", action: nil, keyEquivalent: "")
        about.isEnabled = false
        menu.addItem(about)
        menu.addItem(ActionItem("Quit Forcequitter", key: "q") { NSApplication.quit() })
        return menu
    }

    private var rootTitle: String {
        switch shell.host.root {
        case .on: "Turn Off Root Access"
        case .off: "Turn On Root Access…"
        case .needsApproval: "Approve Root Access…"
        case .unavailable: "Root Access Needs a Signed Build"
        }
    }
}

/// Borderless panel that takes the keyboard without activating the app, like Spotlight.
final class Panel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
    }
}

/// Menu item that runs a closure, so the menu needs no target object with selectors.
private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", isOn: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        state = isOn ? .on : .off
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("ActionItem is created in code only")
    }

    @objc private func run() {
        handler()
    }
}
