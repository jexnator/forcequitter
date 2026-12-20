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
    /// The pointer that was last asked for, so that it changes when the tool does.
    private var pointer: NSCursor?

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
        // Only for the colour that is taken out of the picture: it is shown while the pointer moves.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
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
        if pointer != cursor {
            pointer = cursor
            window?.invalidateCursorRects(for: self)
        }
    }

    private var cursor: NSCursor {
        model.isPicking ? .crosshair : model.tool == .select ? .arrow : model.tool == .text ? .iBeam : .crosshair
    }

    /// Keys that mean the drawing: undo and redo, delete, a letter per tool, and the styles of
    /// text. False for a key that is not for the canvas. While text is being typed only the
    /// styles are taken; every other key belongs to the text.
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if model.showsLettering {
            switch (flags, key) {
            case ([.command], "b"): model.letter { $0.heft = $0.heft == .bold ? .regular : .bold }
            case ([.command], "i"): model.letter { $0.isItalic.toggle() }
            case ([.command], "u"): model.letter { $0.isUnderlined.toggle() }
            case ([.command, .shift], "x"): model.letter { $0.isStruck.toggle() }
            default: break
            }
            if (flags == [.command] && ["b", "i", "u"].contains(key)) || (flags == [.command, .shift] && key == "x") { return true }
        }
        guard model.typing == nil else { return false }
        switch (flags, key) {
        case ([.command], "z"): model.undo()
        case ([.command, .shift], "z"): model.redo()
        case ([], _) where event.keyCode == 51 || event.keyCode == 117: model.deleteSelected()
        case ([], "i"):
            // The colour comes out of the picture: the sliders come out with it, to show what was taken.
            model.isMixing = true
            model.isPicking.toggle()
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

    override func mouseMoved(with event: NSEvent) {
        if model.isPicking { model.hover(at: place(event)) }
    }

    override func mouseExited(with event: NSEvent) {
        model.hover(at: nil)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: Typing

    /// A field stands where the text will be for as long as it is typed, set the way the text
    /// will be drawn: same typeface, size and colour, on the same baseline.
    private func showField() {
        guard let typing = model.typing else {
            field?.removeFromSuperview()
            field = nil
            return
        }
        let style = model.style, scale = model.shot.scale * zoom
        let cut = Lettering.cut(style, size: style.textSize * scale), font = cut.font as NSFont
        let field = self.field ?? makeField()
        if self.field == nil {
            self.field = field
            addSubview(field)
            field.stringValue = typing.text
        }
        // The field has the keys for as long as it stands. A text that is rewritten is carried
        // on at its end, not replaced by the first key.
        if field.currentEditor() == nil, window?.makeFirstResponder(field) == true {
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
        // One line, however long: what does not fit is cut off, not wrapped out of sight.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(cgColor: style.ink.color) ?? .labelColor, .paragraphStyle: paragraph]
        if style.isUnderlined { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.isStruck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if cut.isLeaned { attributes[.obliqueness] = Lettering.lean }
        field.font = font
        field.textColor = attributes[.foregroundColor] as? NSColor
        // The lines under and through the words and the lean are not the field's to set: they
        // go to the text that is being edited, and to what is typed next.
        if let editor = field.currentEditor() as? NSTextView, let storage = editor.textStorage {
            // Only the older of the two text systems leans letters over. Asking the editor for
            // its layout manager is the documented way to have it use that one; should that ever
            // stop working, the text is typed upright and still drawn leaned.
            if cut.isLeaned { _ = editor.layoutManager }
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
            editor.typingAttributes = attributes
        }
        let words = NSAttributedString(string: field.stringValue.isEmpty ? "Type" : field.stringValue, attributes: attributes).size().width
        let width = max(words + font.pointSize * 1.5, font.pointSize * 4), x = typing.origin.x * zoom
        // The field keeps two points to the left of its words, and sets them from its top by the font's ascent.
        let left = Lettering.inset(scale: scale) - 2, top = Lettering.baseline(style, scale: scale) - font.ascender.rounded()
        field.frame = CGRect(x: x + left, y: typing.origin.y * zoom + top, width: min(width, bounds.width - x - left), height: ceil(font.ascender - font.descender + font.leading) + 2)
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
        // What was pasted takes the look of what is typed here.
        showField()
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
