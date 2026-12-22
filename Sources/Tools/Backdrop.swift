import AppKit
import DesignKit
import SwiftUI

/// A calm surface over the desktop of every display, for as long as somebody presents: icons,
/// widgets and the wallpaper are out of sight, and every window stays in front of it. Nothing of
/// macOS is changed, so nothing is left behind whatever becomes of the app.
@MainActor
final class Backdrop {
    /// Right above everything that belongs to the desktop, and below every window of an app.
    private static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 20)

    private var panels: [NSPanel] = []
    private var watch: (any NSObjectProtocol)?

    init() {
        lay()
        // A projector that is plugged in later is covered as well.
        watch = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lay() }
        }
    }

    func end() {
        watch.map(NotificationCenter.default.removeObserver)
        watch = nil
        panels.forEach { $0.orderOut(nil) }
        panels = []
    }

    private func lay() {
        panels.forEach { $0.orderOut(nil) }
        panels = NSScreen.screens.map { screen in
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = Self.level
            panel.backgroundColor = NSColor(Theme.frame)
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            // It takes the clicks as well: one on an icon nobody sees must not open anything.
            panel.ignoresMouseEvents = false
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            panel.orderFrontRegardless()
            return panel
        }
    }
}
