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
/// drags a frame, clicks a window or takes a whole display; that part comes out of the veil
/// with the tools right underneath. Until one of them is used the frame can still be put right;
/// then it turns into a canvas. Copy, save or Escape at any moment, and it is gone.
@MainActor
enum Stage {
    enum Start: Equatable, Sendable {
        /// The user chooses: a frame by dragging, a window by clicking.
        case pick
        /// A whole display, with nothing to choose.
        case display(CGDirectDisplayID)
    }

    /// What the stage is opened for.
    enum Use: Equatable, Sendable {
        /// The chosen part becomes a canvas to draw on.
        case edit
        /// The choice is the answer, the moment it is drawn: it comes back to be read.
        case read
        /// Where the frame stands is the answer, once it is put right and accepted: for a recording.
        case frame
    }

    /// What the user decided to do with what they captured.
    enum Outcome: @unchecked Sendable {
        case copy(Shot)
        case save(Shot)
        case pin(Shot)
        /// Read the text in it; the picture comes without anything drawn on it.
        case read(Shot)
        /// The frame itself, in the global coordinates of the displays.
        case area(CGRect, on: CGDirectDisplayID)
    }

    private static var session: Session?

    static var isOpen: Bool { session != nil }

    /// Nil if the user backed out.
    static func run(_ frozen: [Frozen], start: Start, windows: [WindowInfo], use: Use = .edit) async -> Outcome? {
        session?.finish(nil)
        return await withCheckedContinuation { continuation in
            session = Session(frozen, start: start, windows: windows, use: use) { outcome in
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

    /// Where the row of tools goes: right under what was chosen, above it if there is no room
    /// below, and inside its lower edge if it fills the display. Its second row comes out on the
    /// side away from the capture, or upward where the tools stand inside it.
    /// - Parameters:
    ///   - hole: What was chosen, counted from the top left of the display.
    ///   - display: The display in the coordinates of all screens, which count from the bottom left.
    static func place(under hole: CGRect, in display: CGRect) -> (origin: CGPoint, opensUpward: Bool) {
        let chosen = CGRect(x: display.minX + hole.minX, y: display.maxY - hole.maxY, width: hole.width, height: hole.height)
        let area = display.insetBy(dx: 8, dy: 8), bar = Toolbar.bar, both = Toolbar.size(hasDrawer: true).height
        let x = min(max(chosen.midX - bar.width / 2, area.minX), max(area.maxX - bar.width, area.minX))
        if chosen.minY - 10 - both >= area.minY { return (CGPoint(x: x, y: chosen.minY - 10 - bar.height), false) }
        if chosen.maxY + 10 + both <= area.maxY { return (CGPoint(x: x, y: chosen.maxY + 10), true) }
        return (CGPoint(x: x, y: chosen.minY + 14), true)
    }

    /// The window around the tools, with room for their shadow.
    static func frame(of bar: (origin: CGPoint, opensUpward: Bool), hasDrawer: Bool) -> CGRect {
        let size = Toolbar.size(hasDrawer: hasDrawer), extra = size.height - Toolbar.bar.height
        return CGRect(x: bar.origin.x, y: bar.opensUpward ? bar.origin.y : bar.origin.y - extra, width: size.width, height: size.height)
            .insetBy(dx: -Toolbar.margin, dy: -Toolbar.margin)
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
    /// Where the row of tools stands on the screen, and to which side its second row comes out.
    private var bar: (origin: CGPoint, opensUpward: Bool)?
    /// What the tools stand under while the frame can still be put right: nothing is drawn on it yet.
    private var draft: CanvasModel?
    private var canvas: (model: CanvasModel, view: CanvasView)?
    private let onDone: @MainActor (Stage.Outcome?) -> Void
    private let use: Stage.Use
    /// Escape, taken from every app for as long as the stage is up. The stage covers every
    /// display, so the way out must work whoever has the keyboard at that moment.
    private lazy var escape = Hotkey { [weak self] in self?.backOut() }

    init(_ frozen: [Frozen], start: Stage.Start, windows: [WindowInfo], use: Stage.Use, onDone: @escaping @MainActor (Stage.Outcome?) -> Void) {
        self.onDone = onDone
        self.use = use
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
            // A frame for a recording is said to be the one with OK. One for a picture needs no
            // such word: its tools are there at once, and using one of them says it.
            let view = StageView(shot: shot, display: screen.displayID, windows: windows, isDirect: use == .read, asksForOK: use == .frame) { [weak self] view, hole in
                // No part chosen means: a right click, which is another way out.
                if let hole { self?.edit(hole, on: view) } else { self?.finish(nil) }
            }
            view.onFrame = { [weak self, weak view] hole, isSettled in
                guard let self, let view else { return }
                follow(hole, isSettled: isSettled, on: view)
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
            // A whole display for a picture is a frame like any other, with its tools at once.
            if use == .edit { view.propose(view.bounds) } else { edit(view.bounds, on: view) }
        }
    }

    /// The part that was chosen is the answer: read, taken as the place of a recording, or
    /// turned into the canvas.
    private func edit(_ hole: CGRect, on view: StageView) {
        guard canvas == nil, let piece = view.piece(in: hole) else { return }
        switch use {
        case .read: return finish(.read(piece))
        // The view covers its display, and both count from the top left corner.
        case .frame: return finish(.area(hole.offsetBy(dx: CGDisplayBounds(view.display).minX, dy: CGDisplayBounds(view.display).minY), on: view.display))
        case .edit: break
        }
        // A double click inside the frame: it is the one, before any tool was touched.
        if draft == nil { follow(hole, isSettled: true, on: view) }
        if let draft { begin(draft, in: hole, on: view) }
    }

    /// A frame for a picture stands, moves or is gone: the tools stand under it, go with it,
    /// or go away. They are there before the frame is final, with nothing in hand yet.
    private func follow(_ hole: CGRect?, isSettled: Bool, on view: StageView) {
        guard use == .edit, canvas == nil else { return }
        guard let hole, let window = view.window, let screen = window.screen else { return dismissTools() }
        let bar = Stage.place(under: hole, in: screen.frame)
        self.bar = bar
        // While the frame is on the move the tools only keep up with it.
        if !isSettled, let tools, draft != nil { return tools.setFrame(Stage.frame(of: bar, hasDrawer: false), display: true) }
        guard let piece = view.piece(in: hole), let model = CanvasModel(shot: piece, isLoose: true) else { return dismissTools() }
        draft = model
        // One frame at a time: one that was left standing on another display is gone.
        for other in panels.compactMap({ $0.contentView as? StageView }) where other !== view { other.clear() }
        let actions = CanvasActions(copy: { [weak self] in self?.deliver { .copy($0) } }, save: { [weak self] in self?.deliver { .save($0) } },
                                    pin: { [weak self] in self?.deliver { .pin($0) } }, read: { [weak self] in self?.finish(.read(model.shot)) },
                                    close: { [weak self] in self?.finish(nil) })
        let host = NSHostingView(rootView: Toolbar(model: model, actions: actions, opensUpward: bar.opensUpward).padding(Toolbar.margin))
        // The window is sized here, not by what is in it.
        host.sizingOptions = []
        let tools = self.tools ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        if self.tools == nil {
            tools.isOpaque = false
            tools.backgroundColor = .clear
            // The tools draw their own shadow: the window's would not follow the row that comes and goes.
            tools.hasShadow = false
            tools.isReleasedWhenClosed = false
            tools.animationBehavior = .none
            tools.becomesKeyOnlyIfNeeded = true
            tools.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            window.addChildWindow(tools, ordered: .above)
            self.tools = tools
        }
        tools.contentView = host
        tools.setFrame(Stage.frame(of: bar, hasDrawer: false), display: true)
        tools.orderFrontRegardless()
        // The first thing done with the tools says that the frame is the one.
        withObservationTracking {
            _ = model.isLoose
        } onChange: { [weak self, weak view] in
            Task { @MainActor in
                guard let self, let view, self.draft === model, !model.isLoose, let hole = view.hole else { return }
                self.begin(model, in: hole, on: view)
            }
        }
    }

    /// The frame is final: what is in it becomes the canvas, and the tools are for drawing on it.
    private func begin(_ model: CanvasModel, in hole: CGRect, on view: StageView) {
        guard canvas == nil else { return }
        // Said to be the one by a double click, with no tool touched: the one that waited is in hand now.
        model.takeUp()
        let canvasView = CanvasView(model: model)
        canvasView.frame = hole
        view.begin(canvasView, in: hole)
        canvas = (model, canvasView)
        draft = nil
        panels.forEach { ($0.contentView as? StageView)?.isLocked = true }
        view.window?.makeKey()
        view.window?.makeFirstResponder(canvasView)
        followDrawer()
    }

    private func dismissTools() {
        draft = nil
        bar = nil
        guard let tools else { return }
        tools.parent?.removeChildWindow(tools)
        tools.orderOut(nil)
        tools.contentView = nil
        tools.close()
        self.tools = nil
    }

    /// The window of the tools is as large as the tools are, with their second row out or in.
    private func followDrawer() {
        guard let canvas, let tools, let bar else { return }
        withObservationTracking {
            tools.setFrame(Stage.frame(of: bar, hasDrawer: canvas.model.hasDrawer), display: true)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followDrawer() }
        }
    }

    /// Keys while the stage is up. False lets the key go on to whoever has the focus.
    private func key(_ event: NSEvent, on view: StageView) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        guard let canvas else {
            switch event.keyCode {
            case 53: finish(nil)
            // Return: the frame that stands is copied as it is, or, for a recording, said to be
            // the one. Without a frame, Return or Space takes the whole display, to save
            // dragging across all of it.
            case 36, 76, 49:
                if view.isAdjusting {
                    if event.keyCode != 49 { use == .edit ? deliver { .copy($0) } : view.accept() }
                } else if use == .edit {
                    view.propose(view.bounds)
                } else {
                    edit(view.bounds, on: view)
                }
            default:
                // The frame stands and nothing is in hand yet: it is copied or saved as it is,
                // and the key of a tool takes that tool up.
                guard let draft, view.isAdjusting else { return false }
                switch (flags, key) {
                case ([.command], "c"): deliver { .copy($0) }
                case ([.command], "s"): deliver { .save($0) }
                case ([], _):
                    guard let tool = CanvasModel.Tool.allCases.first(where: { $0.key == key }) else { return false }
                    draft.tool = tool
                default: return false
                }
            }
            return true
        }
        // While text is typed only its styles are keys of the stage; the rest is the text's.
        guard canvas.model.typing == nil else { return canvas.view.handle(event) }
        switch (flags, key) {
        case ([.command], "c"): deliver { .copy($0) }
        case ([.command], "s"): deliver { .save($0) }
        case ([], _) where event.keyCode == 53: finish(nil)
        case ([], _) where event.keyCode == 36: deliver { .copy($0) }
        default: return canvas.view.handle(event)
        }
        return true
    }

    /// Escape: out of the text that is being typed, out of taking a colour, or out of the stage.
    private func backOut() {
        if let canvas, canvas.model.typing != nil {
            canvas.model.cancelTyping()
            canvas.view.window?.makeFirstResponder(canvas.view)
        } else if let canvas, canvas.model.isPicking {
            canvas.model.isPicking = false
        } else {
            finish(nil)
        }
    }

    /// Hands over what is in the frame, with whatever was drawn on it.
    private func deliver(_ outcome: (Shot) -> Stage.Outcome) {
        guard let model = canvas?.model ?? draft, let image = model.rendered() else { return finish(nil) }
        finish(outcome(Shot(image: image, scale: model.shot.scale)))
    }

    func finish(_ outcome: Stage.Outcome?) {
        guard !panels.isEmpty || tools != nil else { return }
        escape.set(nil)
        canvas?.view.close()
        canvas = nil
        dismissTools()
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
///
/// Choosing has two steps. First a frame is drawn or a window is clicked. Then the frame stays
/// open to be put right: moved as a whole, or pulled at its corners and edges, until it is said
/// to be the one. For a picture that is the first use of a tool, or a double click; for a
/// recording, Return or the OK button.
final class StageView: NSView {
    let display: CGDirectDisplayID
    /// Set once a part was chosen on any display: from then on nothing else can be chosen.
    var isLocked = false

    private let shot: Shot
    private let windows: [CGRect]
    /// What is drawn or clicked is taken as it is, with nothing to put right.
    private let isDirect: Bool
    /// The frame is said to be the one with an OK button under it.
    private let asksForOK: Bool
    private let onChoose: @MainActor (StageView, CGRect?) -> Void
    /// Says where the frame is while it is put right, and when it has come to rest; nil while
    /// there is none, as when a new one is being drawn.
    var onFrame: (@MainActor (CGRect?, _ isSettled: Bool) -> Void)?
    private let picture = CALayer(), veil = CAShapeLayer(), rim = CAShapeLayer(), knobs = CAShapeLayer(), label = CATextLayer()
    private var confirm: NSView?
    /// The frame that is drawn, lit up or being put right, in points of this display.
    private(set) var hole: CGRect?
    /// The frame is drawn and can still be put right.
    private(set) var isAdjusting = false
    private var isChosen = false
    private var grip: Grip?

    /// What the pointer has hold of while its button is down.
    private enum Grip {
        /// A new frame, from where the button went down.
        case drawing(from: CGPoint)
        /// The whole frame, held at this distance from its corner.
        case moving(offset: CGSize)
        /// A corner or an edge: which of the four sides follow the pointer.
        case pulling(left: Bool, top: Bool, right: Bool, bottom: Bool)
    }

    /// - Parameters:
    ///   - isDirect: The frame is taken the moment it is drawn: for a capture that is only read.
    ///   - asksForOK: An OK button stands under the frame while it is put right.
    ///   - onChoose: A part of this display was chosen; nil if the user backed out.
    init(shot: Shot, display: CGDirectDisplayID, windows: [WindowInfo], isDirect: Bool = false, asksForOK: Bool = false,
         onChoose: @escaping @MainActor (StageView, CGRect?) -> Void) {
        self.shot = shot
        self.display = display
        self.isDirect = isDirect
        self.asksForOK = asksForOK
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
        knobs.fillColor = NSColor.white.cgColor
        knobs.strokeColor = NSColor(Theme.signal).cgColor
        knobs.lineWidth = 1.5
        label.fontSize = 11
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.alignmentMode = .center
        label.foregroundColor = NSColor.white.cgColor
        label.backgroundColor = NSColor(Theme.signal).cgColor
        label.cornerRadius = 5
        [picture, veil, rim, knobs, label].forEach { layer?.addSublayer($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityLabel("Frozen display. Drag a frame or click a window and put it right. Its tools stand under it; Return copies it. Return alone takes the whole display.")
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

    /// The pointer says what a press would do here: draw, move the frame, or pull at one of its sides.
    func cursor(at point: CGPoint) -> NSCursor {
        guard !isLocked else { return .arrow }
        guard isAdjusting, let hole else { return .crosshair }
        if let handle = Self.handles(of: hole).first(where: { hypot($0.point.x - point.x, $0.point.y - point.y) <= 9 }) {
            if handle.left != handle.right, handle.top == handle.bottom { return .resizeLeftRight }
            if handle.top != handle.bottom, handle.left == handle.right { return .resizeUpDown }
            // A corner: macOS has had a pointer for it only since 15.
            if #available(macOS 15.0, *) {
                return .frameResize(position: handle.top ? (handle.left ? .topLeft : .topRight) : (handle.left ? .bottomLeft : .bottomRight), directions: .all)
            }
            return .crosshair
        }
        return hole.contains(point) ? .openHand : .crosshair
    }

    override func cursorUpdate(with event: NSEvent) {
        cursor(at: point(of: event)).set()
    }

    /// The chosen part of the frozen picture, as a capture of its own.
    func piece(in hole: CGRect) -> Shot? {
        let zoom = CGFloat(shot.image.width) / max(bounds.width, 1)
        let area = CGRect(x: hole.minX * zoom, y: hole.minY * zoom, width: hole.width * zoom, height: hole.height * zoom)
        return Composer.crop(shot.image, to: area).map { Shot(image: $0, scale: shot.scale) }
    }

    /// The frame as it stands is the one: it becomes the canvas.
    func accept() {
        guard isAdjusting, let hole, !isLocked else { return }
        onChoose(self, hole.integral)
    }

    /// Takes the frame away again, as if none had been drawn.
    func clear() {
        guard !isLocked, hole != nil else { return }
        hole = nil
        isAdjusting = false
        show()
    }

    /// Sets a frame as if it had been drawn: open to be put right, with whatever goes with it.
    func propose(_ rect: CGRect) {
        guard !isLocked else { return }
        hole = rect.intersection(bounds).integral
        isAdjusting = true
        show()
        onFrame?(hole, true)
    }

    /// The canvas takes the place of the hole; from here on it has the pointer.
    func begin(_ canvas: CanvasView, in hole: CGRect) {
        self.hole = hole
        isChosen = true
        isAdjusting = false
        confirm?.removeFromSuperview()
        confirm = nil
        addSubview(canvas)
        window?.invalidateCursorRects(for: self)
        show()
    }

    /// The eight places a frame can be pulled at: its corners and the middles of its edges.
    private static func handles(of rect: CGRect) -> [(point: CGPoint, left: Bool, top: Bool, right: Bool, bottom: Bool)] {
        [(CGPoint(x: rect.minX, y: rect.minY), true, true, false, false), (CGPoint(x: rect.midX, y: rect.minY), false, true, false, false),
         (CGPoint(x: rect.maxX, y: rect.minY), false, true, true, false), (CGPoint(x: rect.maxX, y: rect.midY), false, false, true, false),
         (CGPoint(x: rect.maxX, y: rect.maxY), false, false, true, true), (CGPoint(x: rect.midX, y: rect.maxY), false, false, false, true),
         (CGPoint(x: rect.minX, y: rect.maxY), true, false, false, true), (CGPoint(x: rect.minX, y: rect.midY), true, false, false, false)]
    }

    private func show() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        [picture, veil, rim, knobs].forEach { $0.frame = bounds }
        let shade = CGMutablePath(), frame = CGMutablePath(), dots = CGMutablePath()
        shade.addRect(bounds)
        if let hole, hole.width > 0, hole.height > 0 {
            shade.addRect(hole)
            frame.addRect(hole.insetBy(dx: -0.75, dy: -0.75))
            if isAdjusting {
                for handle in Self.handles(of: hole) { dots.addEllipse(in: CGRect(x: handle.point.x - 4.5, y: handle.point.y - 4.5, width: 9, height: 9)) }
            }
        }
        veil.path = shade
        // A light veil says "this stands still"; once something is chosen the rest steps back.
        veil.opacity = hole == nil ? 0.22 : 0.55
        rim.path = frame
        knobs.path = dots
        if let hole, hole.width > 0, !isChosen {
            let text = "\(Int(hole.width)) × \(Int(hole.height))"
            let width = CGFloat(text.count) * 7 + 12
            label.string = text
            label.isHidden = false
            label.frame = CGRect(x: min(hole.minX, bounds.maxX - width - 4), y: max(hole.minY - 23, 4), width: width, height: 17)
        } else {
            label.isHidden = true
        }
        CATransaction.commit()
        place()
    }

    /// The OK button stands under the frame's right corner, or inside it where there is no room.
    private func place() {
        guard asksForOK, isAdjusting, let hole else {
            confirm?.removeFromSuperview()
            return confirm = nil
        }
        let size = ConfirmBar.size
        let bar = confirm ?? NSHostingView(rootView: ConfirmBar(onAccept: { [weak self] in self?.accept() }, onCancel: { [weak self] in
            guard let self else { return }
            onChoose(self, nil)
        }))
        if confirm == nil {
            confirm = bar
            addSubview(bar)
        }
        let below = hole.maxY + 8
        let y = below + size.height <= bounds.maxY - 4 ? below : hole.maxY - size.height - 8
        bar.frame = CGRect(x: min(max(hole.maxX - size.width, 4), bounds.maxX - size.width - 4), y: y, width: size.width, height: size.height)
    }

    private func point(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = point(of: event)
        if !isChosen { cursor(at: point).set() }
        guard !isLocked, grip == nil, !isAdjusting else { return }
        // The window under the pointer lights up: a click takes it as it is.
        hole = windows.first { $0.contains(point) }?.intersection(bounds)
        show()
    }

    override func mouseDown(with event: NSEvent) {
        guard !isLocked else { return }
        window?.makeKey()
        let point = point(of: event)
        if isAdjusting, let hole {
            if let handle = Self.handles(of: hole).first(where: { hypot($0.point.x - point.x, $0.point.y - point.y) <= 9 }) {
                return grip = .pulling(left: handle.left, top: handle.top, right: handle.right, bottom: handle.bottom)
            }
            if hole.contains(point) {
                // A double click inside says: this is it.
                if event.clickCount == 2 { return accept() }
                return grip = .moving(offset: CGSize(width: point.x - hole.minX, height: point.y - hole.minY))
            }
        }
        // Anywhere else a new frame begins.
        if isAdjusting { onFrame?(nil, false) }
        isAdjusting = false
        grip = .drawing(from: point)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isLocked, let grip else { return }
        let point = point(of: event)
        switch grip {
        case .drawing(let anchor):
            let dragged = CGRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y), width: abs(point.x - anchor.x), height: abs(point.y - anchor.y)).intersection(bounds)
            // A hand that only trembled did not mean to draw a frame.
            if dragged.width >= 4 || dragged.height >= 4 { hole = dragged }
        case .moving(let offset):
            guard let hole else { return }
            let x = min(max(point.x - offset.width, 0), bounds.width - hole.width), y = min(max(point.y - offset.height, 0), bounds.height - hole.height)
            self.hole = CGRect(x: x, y: y, width: hole.width, height: hole.height)
        case .pulling(let left, let top, let right, let bottom):
            guard let hole else { return }
            let x = min(max(point.x, 0), bounds.width), y = min(max(point.y, 0), bounds.height)
            // A side that is pulled past its opposite stops a little before it.
            let minX = left ? min(x, hole.maxX - 12) : hole.minX, maxX = right ? max(x, hole.minX + 12) : hole.maxX
            let minY = top ? min(y, hole.maxY - 12) : hole.minY, maxY = bottom ? max(y, hole.minY + 12) : hole.maxY
            self.hole = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        show()
        if isAdjusting { onFrame?(hole, false) }
    }

    override func mouseUp(with event: NSEvent) {
        guard !isLocked, let grip else { return }
        self.grip = nil
        guard case .drawing(let anchor) = grip else {
            // Moved or pulled: this is where it stands now.
            show()
            return onFrame?(hole, true) ?? ()
        }
        let point = point(of: event), isClick = hypot(point.x - anchor.x, point.y - anchor.y) < 4
        // A click takes the window under it; a drag takes the frame that was drawn.
        let chosen = isClick ? windows.first { $0.contains(point) }?.intersection(bounds) : hole
        guard let chosen, chosen.width >= 8, chosen.height >= 8 else {
            hole = nil
            return show()
        }
        hole = chosen.integral
        if isDirect { return onChoose(self, chosen.integral) }
        isAdjusting = true
        show()
        cursor(at: point).set()
        onFrame?(hole, true)
    }

    override func rightMouseDown(with event: NSEvent) {
        if !isLocked { onChoose(self, nil) }
    }
}

/// Says that the frame is the one, or that it is not wanted after all.
private struct ConfirmBar: View {
    let onAccept: () -> Void
    let onCancel: () -> Void

    static let size = CGSize(width: 132, height: 34)

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onAccept) {
                HStack(spacing: 5) {
                    Text("OK").font(.system(size: 12.5, weight: .semibold))
                    Image(systemName: "return").font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(Theme.onSignal)
                .padding(.horizontal, 13)
                .frame(height: 28)
                .background(Theme.signal, in: Capsule(style: .circular))
            }
            .buttonStyle(Pressable())
            .help("Take this frame (Return, or double click inside it)")
            Button(action: onCancel) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.primary).frame(width: 28, height: 28)
                    .background(Theme.control, in: Circle())
            }
            .buttonStyle(Pressable())
            .help("Leave (Esc)")
            .accessibilityLabel("Leave")
        }
        .padding(3)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Theme.canvas, in: Capsule(style: .circular))
        .overlay(Capsule(style: .circular).strokeBorder(Theme.hairline, lineWidth: 1))
        .fontDesign(.rounded)
    }
}
