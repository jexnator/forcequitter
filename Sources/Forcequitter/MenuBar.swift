import AppKit
import DesignKit
import ModuleKit
import QuartzCore
import SwiftUI

/// Owns the status item and the panel that drops down from it.
///
/// The status item is the kill switch itself: it dips and springs back when pressed, stays lit
/// while the panel is open, and flashes whenever a blocked program is stopped.
@MainActor
final class MenuBarController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    /// Exists only while it is on screen; its view tree is released when it closes.
    private var panel: Panel?
    private var closedAt = Date.distantPast
    private var animation: Timer?

    init(model: AppModel) {
        self.model = model
        super.init()
        model.onStrike = { [weak self] in self?.flash() }
        model.onReveal = { [weak self] in self?.open() }
        guard let button = item.button else { return }
        button.image = Mark.statusImage(lit: false)
        button.toolTip = "Forcequitter"
        button.target = self
        button.action = #selector(clicked)
        // Like a real switch and like native menus, it acts when pressed, not when released.
        button.sendAction(on: [.leftMouseDown, .rightMouseUp])
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            // Attached for the duration of one click, so the left button keeps opening the panel.
            item.menu = AppMenu.make(for: model)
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
            item.button?.image = Mark.statusImage(lit: lit)
            return
        }
        let start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let time = CACurrentMediaTime() - start
                let isDone = time >= 0.32
                // A damped spring from 78 % back to full size.
                let scale = isDone ? 1 : 1 - 0.22 * exp(-10 * time) * cos(30 * time)
                self.item.button?.image = Mark.statusImage(lit: lit, scale: scale)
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
            self.item.button?.image = Mark.statusImage(lit: false)
        }
    }

    func open() {
        guard panel == nil, let screen = item.button?.window?.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 6)
        let size = CGSize(width: Theme.panelSize.width, height: min(Theme.panelSize.height, area.height))
        // Hang below the status item. macOS may not have placed it (right after launch, or hidden
        // behind the notch on a crowded menu bar); then the panel takes the top right corner.
        let anchor = item.button.flatMap { button in
            button.window.map { $0.convertToScreen(button.convert(button.bounds, to: nil)) }
        }.flatMap { $0.midY > screen.frame.maxY - 60 && screen.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) ? $0 : nil }
        let x = min(max((anchor?.midX ?? area.maxX) - size.width / 2, area.minX), area.maxX - size.width)
        let top = min(area.maxY, (anchor?.minY ?? area.maxY) - 6)

        let panel = makePanel()
        panel.setFrame(CGRect(x: x, y: top - size.height, width: size.width, height: size.height), display: false)
        self.panel = panel
        model.panelDidOpen()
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
        animation?.invalidate()
        item.button?.image = Mark.statusImage(lit: false)
        closedAt = Date()
        model.panelDidClose()
        Icons.clear()
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }

    private func makePanel() -> Panel {
        let panel = Panel(contentRect: CGRect(origin: .zero, size: Theme.panelSize),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let host = NSHostingView(rootView: PanelView(model: model))
        // The window dictates the size; the content adapts, e.g. on a small display.
        host.sizingOptions = []
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.delegate = self
        panel.onKey = { [weak self] event in self?.handle(event) ?? false }
        return panel
    }

    /// Keyboard control of the panel. Returns false for keys that belong to the search field.
    private func handle(_ event: NSEvent) -> Bool {
        let command = event.modifierFlags.contains(.command), shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 126: model.moveCursor(by: -1, extending: shift)
        case 125: model.moveCursor(by: 1, extending: shift)
        case 36, 76: model.terminate(command ? .block : .quit)
        case 53: if !model.clearInput() { close() }
        default:
            guard command, let key = event.charactersIgnoringModifiers else { return false }
            if key == "q" {
                NSApp.terminate(nil)
            } else if key == "a" {
                // Deliberately not "select the search text": the rows are what an action applies to.
                model.selectAll()
            } else if let number = Int(key), let tab = AppModel.Tab(rawValue: number - 1) {
                model.tab = tab
            } else {
                return false
            }
        }
        return true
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

/// The app's only menu, shared by the header button and a right-click on the status item.
@MainActor
enum AppMenu {
    static func make(for model: AppModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionItem("Launch at Login", isOn: model.launchesAtLogin) { model.toggleLaunchAtLogin() })
        let root = ActionItem(rootTitle(model.root)) { model.switchRoot() }
        root.isEnabled = model.root != .unavailable
        menu.addItem(root)
        menu.addItem(.separator())
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development build"
        let about = NSMenuItem(title: "Forcequitter \(version)", action: nil, keyEquivalent: "")
        about.isEnabled = false
        menu.addItem(about)
        menu.addItem(ActionItem("Quit Forcequitter", key: "q") { NSApp.terminate(nil) })
        return menu
    }

    static func pop(for model: AppModel) {
        make(for: model).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private static func rootTitle(_ state: RootAccess.State) -> String {
        switch state {
        case .on: "Turn Off Root Access"
        case .off: "Turn On Root Access…"
        case .needsApproval: "Approve Root Access…"
        case .unavailable: "Root Access Needs a Signed Build"
        }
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
