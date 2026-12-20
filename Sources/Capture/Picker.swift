import AppKit
import CaptureCore
import DesignKit

/// Lets the user choose what to capture with the pointer: a frame by dragging, or a window by
/// clicking it. Its windows exist from the first call until the choice is made, and not a moment longer.
@MainActor
enum Picker {
    enum Mode: Sendable {
        case area, window
    }

    private static var session: Session?

    /// Nil if the user backed out with Escape or with a click that drew no frame.
    static func pick(_ mode: Mode, among windows: [WindowInfo]) async -> Target? {
        session?.finish(nil)
        return await withCheckedContinuation { continuation in
            session = Session(mode: mode, candidates: windows) { target in
                session = nil
                continuation.resume(returning: target)
            }
        }
    }

    /// The display the pointer is on, which is the one the user is looking at.
    static func screenUnderPointer() -> CGDirectDisplayID {
        let pointer = NSEvent.mouseLocation
        return (NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main)?.displayID ?? CGMainDisplayID()
    }

    /// One veil per display, and the one answer they give together.
    @MainActor
    private final class Session {
        private var veils: [Veil] = []
        private let onDone: @MainActor (Target?) -> Void

        init(mode: Mode, candidates: [WindowInfo], onDone: @escaping @MainActor (Target?) -> Void) {
            self.onDone = onDone
            for screen in NSScreen.screens {
                let veil = Veil(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                veil.isOpaque = false
                veil.backgroundColor = .clear
                veil.hasShadow = false
                veil.level = .screenSaver
                veil.ignoresMouseEvents = false
                veil.acceptsMouseMovedEvents = true
                veil.isReleasedWhenClosed = false
                veil.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                let view = PickerView(mode: mode, candidates: candidates, display: screen.displayID) { [weak self] in self?.finish($0) }
                veil.contentView = view
                veil.setFrame(screen.frame, display: true)
                veil.orderFrontRegardless()
                veil.makeFirstResponder(view)
                veils.append(veil)
            }
            // The veil under the pointer takes the keys. It does so without making this app the
            // active one, so the window in front keeps looking the way it does while it is used.
            let pointer = NSEvent.mouseLocation
            (veils.first { $0.frame.contains(pointer) } ?? veils.first)?.makeKey()
            NSCursor.crosshair.push()
        }

        func finish(_ target: Target?) {
            guard !veils.isEmpty else { return }
            NSCursor.pop()
            veils.forEach { veil in
                veil.orderOut(nil)
                veil.contentView = nil
                veil.close()
            }
            veils = []
            onDone(target)
        }
    }

    /// A borderless panel does not take keys unless it says it can.
    private final class Veil: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
    }
}

/// Dims one display and draws the frame or the window under the pointer. Flipped, so that its
/// coordinates are those of the display the way ScreenCaptureKit counts them: from the top left.
private final class PickerView: NSView {
    private let mode: Picker.Mode
    private let candidates: [WindowInfo]
    private let display: CGDirectDisplayID
    private let onDone: @MainActor (Target?) -> Void
    /// Top left corner of this display among all displays.
    private let origin: CGPoint
    private var anchor: CGPoint?
    private var selection: CGRect?

    init(mode: Picker.Mode, candidates: [WindowInfo], display: CGDirectDisplayID, onDone: @escaping @MainActor (Target?) -> Void) {
        self.mode = mode
        self.candidates = candidates
        self.display = display
        self.onDone = onDone
        origin = CGDisplayBounds(display).origin
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.3).setFill()
        bounds.fill()
        guard let selection, selection.width > 0, selection.height > 0 else { return }
        // The chosen part is shown as it is; everything else stays dimmed.
        NSColor.clear.setFill()
        selection.fill(using: .copy)
        let frame = NSBezierPath(rect: selection.insetBy(dx: -0.75, dy: -0.75))
        frame.lineWidth = 1.5
        NSColor(Theme.signal).setStroke()
        frame.stroke()
        let text = "\(Int(selection.width)) × \(Int(selection.height))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attributes)
        let plate = CGRect(x: selection.minX, y: min(selection.maxY + 6, bounds.maxY - size.height - 10), width: size.width + 12, height: size.height + 6)
        NSColor(Theme.signal).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 5, yRadius: 5).fill()
        text.draw(at: CGPoint(x: plate.minX + 6, y: plate.minY + 3), withAttributes: attributes)
    }

    private func point(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func mouseMoved(with event: NSEvent) {
        guard mode == .window else { return }
        let global = CGPoint(x: origin.x + point(of: event).x, y: origin.y + point(of: event).y)
        // The list comes front to back, so the first hit is the window that is seen there.
        selection = candidates.first { $0.frame.contains(global) }.map { $0.frame.offsetBy(dx: -origin.x, dy: -origin.y).intersection(bounds) }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = point(of: event)
        if mode == .window {
            let global = CGPoint(x: origin.x + point.x, y: origin.y + point.y)
            return onDone(candidates.first { $0.frame.contains(global) }.map { .window($0.id) })
        }
        anchor = point
        selection = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .area, let anchor else { return }
        let point = point(of: event)
        selection = CGRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y), width: abs(point.x - anchor.x), height: abs(point.y - anchor.y))
            .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard mode == .area else { return }
        // A click that drew nothing is a way out, like Escape.
        guard let selection, selection.width >= 4, selection.height >= 4 else { return onDone(nil) }
        onDone(.area(selection.offsetBy(dx: origin.x, dy: origin.y), on: display))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onDone(nil) }
    }
}
