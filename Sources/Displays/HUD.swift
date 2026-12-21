import AppKit
import DesignKit
import SwiftUI

/// The sign that answers a key press: what changed, and where it stands now. It appears on the
/// display the key acted on, since that may not be the one the user is looking at.
@MainActor
final class HUD {
    /// One sign per display, since one press can move several displays at once.
    private var windows: [CGDirectDisplayID: NSPanel] = [:]

    func show(symbol: String, fraction: Double, on display: CGDirectDisplayID) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == display }) else { return }
        let window = windows[display] ?? make()
        windows[display] = window
        window.contentView = NSHostingView(rootView: Gauge(symbol: symbol, fraction: fraction))
        let size = CGSize(width: 232, height: 48)
        window.setFrame(CGRect(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.minY + 96, width: size.width, height: size.height), display: true)
        window.orderFrontRegardless()
    }

    func hide() {
        windows.values.forEach { $0.orderOut(nil) }
    }

    private func make() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        // One above the shade, so the sign itself is never dimmed away.
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return window
    }
}

/// Sixteen segments, one per key press.
private struct Gauge: View {
    let symbol: String
    let fraction: Double

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.primary).frame(width: 20)
            HStack(spacing: 3) {
                ForEach(0..<16, id: \.self) { index in
                    Capsule(style: .circular).fill(Double(index) + 0.5 < fraction * 16 ? Theme.signal : Theme.highlight).frame(width: 7, height: 12)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(width: 232, height: 48)
        .background(Theme.canvas, in: Capsule(style: .circular))
        .overlay(Capsule(style: .circular).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
