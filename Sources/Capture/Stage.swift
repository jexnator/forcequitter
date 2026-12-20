import AppKit
import CaptureCore
import DesignKit
import ModuleKit
import SwiftUI

/// One display as it looked at the moment of the capture.
struct Frozen: @unchecked Sendable {
    let display: CGDirectDisplayID
    let shot: Shot
}

/// The capture, right where it was taken. Every display stands still under a veil. The user
/// drags a frame, clicks a window or takes a whole display; that part comes out of the veil and
/// turns into a canvas with its tools right underneath. Copy, save or Escape, and it is gone.
@MainActor
enum Stage {
    enum Start: Equatable, Sendable {
        /// The user chooses: a frame by dragging, a window by clicking.
        case pick
        /// A whole display, with nothing to choose.
        case display(CGDirectDisplayID)
    }

    /// What the user decided to do with what they captured.
    enum Outcome: @unchecked Sendable {
        case copy(Shot)
        case save(Shot)
        case pin(Shot)
        /// Read the text in it; the picture comes without anything drawn on it.
        case read(Shot)
    }

    private static var session: Session?

    static var isOpen: Bool { session != nil }

    /// Nil if the user backed out.
    /// - Parameter isQuick: The choice is the answer: what was chosen comes back to be read,
    ///   with nothing to draw on it.
    static func run(_ frozen: [Frozen], start: Start, windows: [WindowInfo], isQuick: Bool = false) async -> Outcome? {
        session?.finish(nil)
        return await withCheckedContinuation { continuation in
            session = Session(frozen, start: start, windows: windows, isQuick: isQuick) { outcome in
                session = nil
                continuation.resume(returning: outcome)
            }
        }
    }

    static func cancel() {
        session?.finish(nil)
    }

    /// The display the pointer is on, which is the one the user is looking at.
    static func displayUnderPointer() -> CGDirectDisplayID {
        let pointer = NSEvent.mouseLocation
        return (NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main)?.displayID ?? CGMainDisplayID()
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
    }
}

/// The veils on all displays, the canvas on one of them, and the one answer they give together.
@MainActor
private final class Session {
    private var panels: [StagePanel] = []
    private var tools: NSPanel?
    private var canvas: (model: CanvasModel, view: CanvasView)?
    private let onDone: @MainActor (Stage.Outcome?) -> Void
    private let isQuick: Bool
    /// Escape, taken from every app for as long as the stage is up. The stage covers every
    /// display, so the way out must work whoever has the keyboard at that moment.
    private lazy var escape = Hotkey { [weak self] in self?.backOut() }

    init(_ frozen: [Frozen], start: Stage.Start, windows: [WindowInfo], isQuick: Bool, onDone: @escaping @MainActor (Stage.Outcome?) -> Void) {
        self.onDone = onDone
        self.isQuick = isQuick
        for screen in NSScreen.screens {
            guard let shot = frozen.first(where: { $0.display == screen.displayID })?.shot else { continue }
            let panel = StagePanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = true
            panel.backgroundColor = .black
            panel.hasShadow = false
            panel.level = .screenSaver
            panel.acceptsMouseMovedEvents = true
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let view = StageView(shot: shot, display: screen.displayID, windows: windows) { [weak self] view, hole in
                // No part chosen means: a right click, which is another way out.
                if let hole { self?.edit(hole, on: view) } else { self?.finish(nil) }
            }
            panel.contentView = view
            panel.onKey = { [weak self, weak view] event in
                guard let self, let view else { return false }
                return key(event, on: view)
            }
            panel.setFrame(screen.frame, display: true)
            panel.orderFrontRegardless()
            panel.makeFirstResponder(view)
            panels.append(panel)
        }
        guard !panels.isEmpty else {
            onDone(nil)
            return
        }
        escape.set(Shortcut(keyCode: 53, modifiers: 0, label: "Esc"))
        // The veil under the pointer takes the keys, without making this app the active one: the
        // window in front keeps looking the way it does while it is used.
        let pointer = NSEvent.mouseLocation
        (panels.first { $0.frame.contains(pointer) } ?? panels[0]).makeKey()
        if case .display(let id) = start, let view = panels.compactMap({ $0.contentView as? StageView }).first(where: { $0.display == id }) {
            edit(view.bounds, on: view)
        }
    }

    /// The part that was chosen becomes the canvas, and the tools appear next to it.
    private func edit(_ hole: CGRect, on view: StageView) {
        guard canvas == nil, let piece = view.piece(in: hole) else { return }
        if isQuick { return finish(.read(piece)) }
        guard let model = CanvasModel(shot: piece) else { return }
        let canvasView = CanvasView(model: model)
        canvasView.frame = hole
        view.begin(canvasView, in: hole)
        canvas = (model, canvasView)
        panels.forEach { ($0.contentView as? StageView)?.isLocked = true }
        view.window?.makeKey()
        view.window?.makeFirstResponder(canvasView)

        let actions = CanvasActions(copy: { [weak self] in self?.deliver { .copy($0) } }, save: { [weak self] in self?.deliver { .save($0) } },
                                    pin: { [weak self] in self?.deliver { .pin($0) } }, read: { [weak self] in self?.finish(.read(model.shot)) },
                                    close: { [weak self] in self?.finish(nil) })
        let tools = NSPanel(contentRect: CGRect(origin: .zero, size: Toolbar.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        tools.isOpaque = false
        tools.backgroundColor = .clear
        tools.hasShadow = true
        tools.isReleasedWhenClosed = false
        tools.animationBehavior = .none
        tools.becomesKeyOnlyIfNeeded = true
        tools.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        tools.contentView = NSHostingView(rootView: Toolbar(model: model, actions: actions))
        if let window = view.window, let screen = window.screen {
            tools.setFrameOrigin(Self.place(Toolbar.size, under: hole, on: screen))
            window.addChildWindow(tools, ordered: .above)
        }
        tools.orderFrontRegardless()
        self.tools = tools
    }

    /// Where the tools go: right under what was chosen, above it if there is no room below, and
    /// inside its lower edge if it fills the display.
    static func place(_ size: CGSize, under hole: CGRect, on screen: NSScreen) -> CGPoint {
        // The view counts from the top left, the screen from the bottom left.
        let chosen = CGRect(x: screen.frame.minX + hole.minX, y: screen.frame.maxY - hole.maxY, width: hole.width, height: hole.height)
        let area = screen.frame.insetBy(dx: 8, dy: 8)
        let x = min(max(chosen.midX - size.width / 2, area.minX), max(area.maxX - size.width, area.minX))
        let below = chosen.minY - 10 - size.height, above = chosen.maxY + 10
        let y = below >= area.minY ? below : above + size.height <= area.maxY ? above : chosen.minY + 14
        return CGPoint(x: x, y: y)
    }

    /// Keys while the stage is up. False lets the key go on to whoever has the focus.
    private func key(_ event: NSEvent, on view: StageView) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        guard let canvas else {
            switch event.keyCode {
            case 53: finish(nil)
            // Return or Space: the whole display, without dragging across all of it.
            case 36, 49: edit(view.bounds, on: view)
            default: return false
            }
            return true
        }
        // While text is typed, the keys are the text's.
        guard canvas.model.typing == nil else { return false }
        switch (flags, key) {
        case ([.command], "c"): deliver { .copy($0) }
        case ([.command], "s"): deliver { .save($0) }
        case ([], _) where event.keyCode == 53: finish(nil)
        case ([], _) where event.keyCode == 36: deliver { .copy($0) }
        default: return canvas.view.handle(event)
        }
        return true
    }

    /// Escape: out of the text that is being typed, or out of the stage.
    private func backOut() {
        if let canvas, canvas.model.typing != nil {
            canvas.model.cancelTyping()
            canvas.view.window?.makeFirstResponder(canvas.view)
        } else {
            finish(nil)
        }
    }

    private func deliver(_ outcome: (Shot) -> Stage.Outcome) {
        guard let canvas, let image = canvas.model.rendered() else { return finish(nil) }
        finish(outcome(Shot(image: image, scale: canvas.model.shot.scale)))
    }

    func finish(_ outcome: Stage.Outcome?) {
        guard !panels.isEmpty || tools != nil else { return }
        escape.set(nil)
        canvas?.view.close()
        canvas = nil
        if let tools {
            tools.parent?.removeChildWindow(tools)
            tools.orderOut(nil)
            tools.contentView = nil
            tools.close()
        }
        tools = nil
        // The pictures of every display go with their windows.
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panels = []
        onDone(outcome)
    }
}

/// A borderless panel that takes keys, and shows them to the stage before anyone else.
private final class StagePanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
    }
}

/// One display standing still: its picture, the veil over it, and the part that was chosen.
/// Flipped, so that its coordinates are those of the display counted from the top left.
private final class StageView: NSView {
    let display: CGDirectDisplayID
    /// Set once a part was chosen on any display: from then on nothing else can be chosen.
    var isLocked = false

    private let shot: Shot
    private let windows: [CGRect]
    private let onChoose: @MainActor (StageView, CGRect?) -> Void
    private let picture = CALayer(), veil = CAShapeLayer(), rim = CAShapeLayer(), label = CATextLayer()
    private var anchor: CGPoint?
    private var hole: CGRect?
    private var isChosen = false

    /// - Parameter onChoose: A part of this display was chosen; nil if the user backed out.
    init(shot: Shot, display: CGDirectDisplayID, windows: [WindowInfo], onChoose: @escaping @MainActor (StageView, CGRect?) -> Void) {
        self.shot = shot
        self.display = display
        self.onChoose = onChoose
        // Windows come in the coordinates of all displays together; here they are needed in this one's.
        let origin = CGDisplayBounds(display).origin
        self.windows = windows.map { $0.frame.offsetBy(dx: -origin.x, dy: -origin.y) }
        super.init(frame: .zero)
        wantsLayer = true
        picture.contents = shot.image
        picture.contentsGravity = .resize
        veil.fillRule = .evenOdd
        veil.fillColor = NSColor.black.cgColor
        rim.fillColor = nil
        rim.lineWidth = 1.5
        rim.strokeColor = NSColor(Theme.signal).cgColor
        label.fontSize = 11
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.alignmentMode = .center
        label.foregroundColor = NSColor.white.cgColor
        label.backgroundColor = NSColor(Theme.signal).cgColor
        label.cornerRadius = 5
        [picture, veil, rim, label].forEach { layer?.addSublayer($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityLabel("Frozen display. Drag a frame, click a window, or press Return for the whole display.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        show()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        label.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func resetCursorRects() {
        if !isLocked { addCursorRect(bounds, cursor: .crosshair) }
    }

    /// The chosen part of the frozen picture, as a capture of its own.
    func piece(in hole: CGRect) -> Shot? {
        let zoom = CGFloat(shot.image.width) / max(bounds.width, 1)
        let area = CGRect(x: hole.minX * zoom, y: hole.minY * zoom, width: hole.width * zoom, height: hole.height * zoom)
        return Composer.crop(shot.image, to: area).map { Shot(image: $0, scale: shot.scale) }
    }

    /// The canvas takes the place of the hole; from here on it has the pointer.
    func begin(_ canvas: CanvasView, in hole: CGRect) {
        self.hole = hole
        isChosen = true
        addSubview(canvas)
        window?.invalidateCursorRects(for: self)
        show()
    }

    private func show() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        [picture, veil, rim].forEach { $0.frame = bounds }
        let shade = CGMutablePath(), frame = CGMutablePath()
        shade.addRect(bounds)
        if let hole, hole.width > 0, hole.height > 0 {
            shade.addRect(hole)
            frame.addRect(hole.insetBy(dx: -0.75, dy: -0.75))
        }
        veil.path = shade
        // A light veil says "this stands still"; once something is chosen the rest steps back.
        veil.opacity = hole == nil ? 0.22 : 0.55
        rim.path = frame
        if let hole, hole.width > 0, !isChosen {
            let text = "\(Int(hole.width)) × \(Int(hole.height))"
            let width = CGFloat(text.count) * 7 + 12
            label.string = text
            label.isHidden = false
            label.frame = CGRect(x: min(hole.minX, bounds.maxX - width - 4), y: min(hole.maxY + 6, bounds.maxY - 22), width: width, height: 17)
        } else {
            label.isHidden = true
        }
        CATransaction.commit()
    }

    private func point(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !isLocked, anchor == nil else { return }
        // The window under the pointer lights up: a click takes it as it is.
        let point = point(of: event)
        hole = windows.first { $0.contains(point) }?.intersection(bounds)
        show()
    }

    override func mouseDown(with event: NSEvent) {
        guard !isLocked else { return }
        window?.makeKey()
        anchor = point(of: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if !isLocked { onChoose(self, nil) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isLocked, let anchor else { return }
        let point = point(of: event)
        let dragged = CGRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y), width: abs(point.x - anchor.x), height: abs(point.y - anchor.y)).intersection(bounds)
        // A hand that only trembled did not mean to draw a frame.
        if dragged.width >= 4 || dragged.height >= 4 { hole = dragged }
        show()
    }

    override func mouseUp(with event: NSEvent) {
        guard !isLocked, let anchor else { return }
        self.anchor = nil
        let point = point(of: event), isClick = hypot(point.x - anchor.x, point.y - anchor.y) < 4
        // A click takes the window under it; a drag takes the frame that was drawn.
        let chosen = isClick ? windows.first { $0.contains(point) }?.intersection(bounds) : hole
        guard let chosen, chosen.width >= 8, chosen.height >= 8 else {
            hole = nil
            return show()
        }
        hole = chosen.integral
        onChoose(self, chosen.integral)
    }
}
