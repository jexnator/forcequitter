import AppKit
import CaptureCore

/// A capture that floats above everything else, to keep something in view while working
/// elsewhere. Drag it anywhere; a double click or a right click takes it down.
@MainActor
enum Pin {
    /// Returns how to take the pin down, or nil if the file cannot be read.
    /// - Parameter onClose: The user took it down themselves.
    static func show(_ url: URL, onClose: @escaping @MainActor () -> Void) -> (@MainActor () -> Void)? {
        guard let shot = Export.load(url), let screen = NSScreen.main else { return nil }
        // At the size it had on screen, but never more than a good third of the display.
        var size = CGSize(width: CGFloat(shot.image.width) / shot.scale, height: CGFloat(shot.image.height) / shot.scale)
        let fit = min(1, screen.visibleFrame.width * 0.4 / size.width, screen.visibleFrame.height * 0.5 / size.height)
        size = CGSize(width: (size.width * fit).rounded(), height: (size.height * fit).rounded())
        let origin = CGPoint(x: screen.visibleFrame.maxX - size.width - 24, y: screen.visibleFrame.maxY - size.height - 24)

        let panel = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = PinView(image: NSImage(cgImage: shot.image, size: size))
        panel.contentView = view

        let close: @MainActor () -> Void = { [weak panel] in
            panel?.orderOut(nil)
            panel?.contentView = nil
            panel?.close()
        }
        view.onClose = {
            close()
            onClose()
        }
        panel.orderFrontRegardless()
        return close
    }
}

private final class PinView: NSView {
    var onClose: (@MainActor () -> Void)?
    private let image: NSImage

    init(image: NSImage) {
        self.image = image
        super.init(frame: CGRect(origin: .zero, size: image.size))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.black.withAlphaComponent(0.2).cgColor
        toolTip = "Drag to move. Double-click to take down."
        setAccessibilityLabel("Pinned capture")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var mouseDownCanMoveWindow: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds)
    }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 2 { onClose?() }
    }

    override func rightMouseUp(with event: NSEvent) {
        onClose?()
    }
}
