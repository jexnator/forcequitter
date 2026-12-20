import AppKit
import CaptureCore
import DesignKit
import Observation
import SwiftUI

/// Shows a capture with what is drawn on it and takes the pointer: drawing, picking, moving,
/// reshaping, typing. Its size on screen is whatever its frame is; the model counts in pixels.
final class CanvasView: NSView, NSTextFieldDelegate {
    private let model: CanvasModel
    private let picture = CALayer()
    private let chrome = CAShapeLayer()
    private let knobs = CAShapeLayer()
    private let lines = CAShapeLayer()
    private var field: NSTextField?
    private var isWatching = true
    private var tool: CanvasModel.Tool?

    init(model: CanvasModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        picture.contentsGravity = .resize
        picture.minificationFilter = .trilinear
        chrome.fillColor = nil
        chrome.lineWidth = 1
        chrome.lineDashPattern = [4, 3]
        knobs.fillColor = NSColor.white.cgColor
        knobs.lineWidth = 1.5
        lines.fillColor = nil
        lines.lineWidth = 1
        lines.strokeColor = NSColor(Theme.accent).cgColor
        [picture, lines, chrome, knobs].forEach { layer?.addSublayer($0) }
        setAccessibilityLabel("Capture")
        follow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Stops following the model; called when the view is taken down.
    func close() {
        isWatching = false
        field?.removeFromSuperview()
    }

    // MARK: Drawing

    /// Redraws whenever something the view shows has changed in the model.
    private func follow() {
        guard isWatching else { return }
        withObservationTracking {
            show()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    override func layout() {
        super.layout()
        show()
    }

    /// Points on screen per pixel of the capture.
    private var zoom: CGFloat { bounds.width / max(model.size.width, 1) }

    private func show() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        picture.contents = model.preview
        [chrome, knobs, lines].forEach { $0.frame = bounds }
        let zoom = zoom, ink = model.selection.map { NSColor(cgColor: $0.style.ink.color) ?? .white } ?? .white
        let outline = CGMutablePath(), dots = CGMutablePath(), rules = CGMutablePath()
        if let selection = model.selection, model.typing?.id != selection.id {
            let frame = selection.frame(scale: model.shot.scale).applying(CGAffineTransform(scaleX: zoom, y: zoom)).insetBy(dx: -4, dy: -4)
            // A line shows its two ends; everything else a dashed frame as well.
            if selection.handles(scale: model.shot.scale).count != 2 { outline.addRect(frame) }
            for handle in selection.handles(scale: model.shot.scale) {
                dots.addEllipse(in: CGRect(x: handle.x * zoom - 4.5, y: handle.y * zoom - 4.5, width: 9, height: 9))
            }
        }
        for guide in model.guides {
            let position = guide.position * zoom
            rules.move(to: guide.isVertical ? CGPoint(x: position, y: 0) : CGPoint(x: 0, y: position))
            rules.addLine(to: guide.isVertical ? CGPoint(x: position, y: bounds.height) : CGPoint(x: bounds.width, y: position))
        }
        chrome.path = outline
        chrome.strokeColor = NSColor(Theme.accent).cgColor
        knobs.path = dots
        knobs.strokeColor = ink.cgColor
        lines.path = rules
        CATransaction.commit()
        showField()
        // Another tool, another pointer.
        if tool != model.tool {
            tool = model.tool
            window?.invalidateCursorRects(for: self)
        }
    }

    /// Keys that mean the drawing: undo and redo, delete, and a letter per tool. False for a key
    /// that is not for the canvas, and for every key while text is being typed.
    func handle(_ event: NSEvent) -> Bool {
        guard model.typing == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (flags, key) {
        case ([.command], "z"): model.undo()
        case ([.command, .shift], "z"): model.redo()
        case ([], _) where event.keyCode == 51 || event.keyCode == 117: model.deleteSelected()
        case ([], _):
            guard let tool = CanvasModel.Tool.allCases.first(where: { $0.key == key }) else { return false }
            model.tool = tool
        default: return false
        }
        return true
    }

    // MARK: Pointer

    private func place(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(point.x / zoom, 0), model.size.width), y: min(max(point.y / zoom, 0), model.size.height))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        model.press(at: place(event), isDouble: event.clickCount == 2)
    }

    override func mouseDragged(with event: NSEvent) {
        model.drag(to: place(event), isConstrained: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) {
        model.release()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: model.tool == .select ? .arrow : model.tool == .text ? .iBeam : .crosshair)
    }

    // MARK: Typing

    /// A field stands where the text will be, in its colour and size, for as long as it is typed.
    private func showField() {
        guard let typing = model.typing else {
            field?.removeFromSuperview()
            field = nil
            return
        }
        let size = model.style.textSize * model.shot.scale * zoom
        let field = self.field ?? makeField()
        if self.field == nil {
            self.field = field
            addSubview(field)
            field.stringValue = typing.text
            window?.makeFirstResponder(field)
        }
        field.font = .systemFont(ofSize: size, weight: .bold)
        field.textColor = NSColor(cgColor: model.style.ink.color)
        let width = max(field.attributedStringValue.size().width + size * 1.5, size * 4)
        field.frame = CGRect(x: typing.origin.x * zoom, y: typing.origin.y * zoom, width: min(width, bounds.width - typing.origin.x * zoom), height: size * 1.4)
    }

    private func makeField() -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byClipping
        field.placeholderString = "Type"
        field.delegate = self
        return field
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field else { return }
        model.type(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            model.commitTyping()
        case #selector(NSResponder.cancelOperation(_:)):
            model.cancelTyping()
        default:
            return false
        }
        window?.makeFirstResponder(self)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // Clicking somewhere else keeps what was typed.
        model.commitTyping()
    }
}
