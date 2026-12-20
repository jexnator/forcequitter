import AppKit

/// The shade: a black window that lets clicks through and takes away part of a display's light.
/// It works on every display there is, which makes it the way to dim one that cannot be reached
/// otherwise, and the way below zero for one that can.
@MainActor
final class Shades {
    private var windows: [CGDirectDisplayID: NSWindow] = [:]

    /// Brings the windows in line with the wanted amounts. A display without an entry gets no window.
    func show(_ amounts: [CGDirectDisplayID: Double]) {
        for (id, window) in windows where amounts[id] == nil {
            window.orderOut(nil)
            windows[id] = nil
        }
        for (id, amount) in amounts {
            guard let screen = NSScreen.screens.first(where: { $0.displayID == id }) else { continue }
            let window = windows[id] ?? make()
            windows[id] = window
            window.setFrame(screen.frame, display: false)
            window.backgroundColor = NSColor.black.withAlphaComponent(amount)
            window.orderFrontRegardless()
        }
    }

    private func make() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        // Above everything but the pointer, on every space, also over apps in full screen.
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        // A screenshot or a shared screen shows the picture as it is, not as it is dimmed.
        window.sharingType = .none
        return window
    }
}

extension NSScreen {
    /// The identifier CoreGraphics uses for this screen.
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
