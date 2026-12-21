import CaptureCore
import CoreGraphics
import Foundation
import Observation

/// What is drawn on one capture and how it is being worked on: the tool in hand, the style, what
/// is selected, and the picture that shows it all. Everything here counts in pixels of the capture.
@MainActor
@Observable
final class CanvasModel {
    enum Tool: String, CaseIterable, Sendable {
        case select, arrow, line, box, ellipse, step, text, mark, hide

        var title: String {
            switch self {
            case .select: "Select and move"
            case .arrow: "Arrow"
            case .line: "Line"
            case .box: "Frame"
            case .ellipse: "Circle"
            case .step: "Numbered step"
            case .text: "Text"
            case .mark: "Highlight"
            case .hide: "Hide as a mosaic"
            }
        }

        var symbol: String {
            switch self {
            case .select: "cursorarrow"
            case .arrow: "arrow.up.right"
            case .line: "line.diagonal"
            case .box: "rectangle"
            case .ellipse: "circle"
            case .step: "1.circle"
            case .text: "textformat"
            case .mark: "highlighter"
            case .hide: "square.grid.3x3.fill"
            }
        }

        /// The key that picks the tool while the capture is being worked on.
        var key: String {
            switch self {
            case .select: "v"
            case .arrow: "a"
            case .line: "l"
            case .box: "r"
            case .ellipse: "o"
            case .step: "n"
            case .text: "t"
            case .mark: "m"
            case .hide: "h"
            }
        }
    }

    /// Text that is being typed, before it becomes part of the picture.
    struct Typing: Equatable {
        /// Top left corner of the text, in pixels of the capture.
        var origin: CGPoint
        /// The text annotation that is being rewritten; nil for a new one.
        var id: Annotation.ID?
        var text: String
    }

    var tool = Tool.arrow {
        didSet {
            isLoose = false
            if tool != .select, oldValue != tool { selected = nil }
        }
    }
    /// Nothing is in hand yet: the frame around the capture can still be put right, and no
    /// tool is lit. It ends with the first thing that is done with the tools.
    private(set) var isLoose: Bool
    private(set) var style = Style()
    /// The colour the user mixed or took out of the picture. It keeps its place next to the fixed ones.
    private(set) var custom: Ink?
    /// The sliders for a colour of one's own are out.
    var isMixing = false {
        didSet { if !isMixing { isPicking = false } }
    }
    /// The next click on the capture takes the colour under it.
    var isPicking = false {
        didSet { if !isPicking { hovered = nil } }
    }
    /// The colour under the pointer while one is being taken out of the picture.
    private(set) var hovered: Ink?
    /// Where the three sliders stand. Kept apart from the colour, which forgets its place on
    /// the wheel as soon as it turns grey or black.
    private(set) var mixer: (hue: Double, saturation: Double, brightness: Double) = Ink.violet.mix
    private(set) var sheet = Sheet()
    private(set) var selected: Annotation.ID?
    /// The lines something is being lined up along right now.
    private(set) var guides: [Snap.Guide] = []
    private(set) var typing: Typing?
    /// The working copy with everything drawn on it, as it is shown.
    private(set) var preview: CGImage
    /// Sets the result on a background with room around it. Only the saved picture shows it.
    var isDressed = false

    @ObservationIgnored let shot: Shot
    /// The capture at about screen size. Drawing on this instead of the full picture keeps the
    /// editor quick even on a capture of a 5K display.
    @ObservationIgnored private let base: CGImage
    /// Pixels of the working copy per pixel of the capture.
    @ObservationIgnored private let factor: CGFloat
    @ObservationIgnored private var draft: Annotation?
    @ObservationIgnored private var gesture: Gesture?
    /// How far the pointer itself has travelled in this drag, before anything pulled at it.
    @ObservationIgnored private var travel: CGFloat = 0

    private enum Gesture {
        case drawing(from: CGPoint)
        case moving(from: CGPoint, original: Annotation)
        case reshaping(handle: Int)
    }

    /// - Parameter isLoose: The capture is still being framed: see `isLoose`.
    init?(shot: Shot, isLoose: Bool = false) {
        self.isLoose = isLoose
        SystemTypefaces.install
        let longest = CGFloat(max(shot.image.width, shot.image.height))
        let factor = min(1, 2400 / longest)
        let width = Int((CGFloat(shot.image.width) * factor).rounded()), height = Int((CGFloat(shot.image.height) * factor).rounded())
        if factor < 1 {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(shot.image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let small = context.makeImage() else { return nil }
            base = small
        } else {
            base = shot.image
        }
        self.shot = shot
        self.factor = CGFloat(base.width) / CGFloat(shot.image.width)
        preview = base
        // The colour to begin with is one that shows on this capture.
        style.ink = Composer.startingInk(for: base)
    }

    /// Size of the capture in pixels.
    var size: CGSize { CGSize(width: shot.image.width, height: shot.image.height) }

    var selection: Annotation? { sheet.annotation(selected) }

    /// How near the pointer has to be to grab a handle, in pixels of the capture.
    private var grip: CGFloat { 8 * shot.scale }

    // MARK: Style

    /// Whether what is in hand or selected is text, which is when its typeface matters.
    var showsLettering: Bool {
        if tool == .text || typing != nil { return true }
        if case .text = selection?.kind { return true }
        return false
    }

    /// Whether there is more to show than fits in the row of tools.
    var hasDrawer: Bool { isMixing || showsLettering }

    /// The frame is final and the canvas takes the pointer: the tool that was waiting is in hand.
    func takeUp() {
        isLoose = false
    }

    /// A colour or a width chosen in the toolbar goes to what is selected, and to what comes next.
    func setInk(_ ink: Ink) {
        isLoose = false
        style.ink = ink
        restyle()
    }

    func setWidth(_ width: CGFloat) {
        isLoose = false
        style.width = width
        restyle(isContinuing: true)
    }

    /// Turns one of the three sliders. The colour that comes out is the user's own.
    func mix(hue: Double? = nil, saturation: Double? = nil, brightness: Double? = nil) {
        isLoose = false
        mixer = (hue ?? mixer.hue, saturation ?? mixer.saturation, brightness ?? mixer.brightness)
        let ink = Ink(hue: mixer.hue, saturation: mixer.saturation, brightness: mixer.brightness)
        custom = ink
        style.ink = ink
        restyle(isContinuing: true)
    }

    /// The well of the user's own colour was clicked: the sliders come out or go away, and the
    /// colour, if there is one, is the one to draw with.
    func toggleMixer() {
        isLoose = false
        isMixing.toggle()
        if isMixing, let custom, style.ink != custom { setInk(custom) }
    }

    /// The pointer moved over the capture while a colour is being taken from it; nil if it left.
    func hover(at point: CGPoint?) {
        hovered = isPicking ? point.flatMap { Composer.ink(of: shot.image, at: $0) } : nil
    }

    /// Takes the colour of the capture at a point as the user's own.
    private func pick(at point: CGPoint) {
        isPicking = false
        guard let ink = Composer.ink(of: shot.image, at: point) else { return }
        custom = ink
        // A grey has no place on the wheel: the first slider stays where it was.
        let mix = ink.mix
        mixer = (mix.saturation > 0 ? mix.hue : mixer.hue, mix.saturation, mix.brightness)
        setInk(ink)
        sheet.settle()
    }

    /// The typeface, weight or one of the styles of text. Goes to the text that is selected or
    /// being typed, and to the next one.
    func letter(_ change: (inout Style) -> Void) {
        isLoose = false
        change(&style)
        if case .text = selection?.kind { restyle() }
    }

    /// The slider was let go: the next change is a new step back.
    func settleStyle() {
        sheet.settle()
    }

    private func restyle(isContinuing: Bool = false) {
        guard var annotation = selection, annotation.style != style else { return }
        annotation.style = style
        sheet.replace(annotation, isContinuing: isContinuing)
        refresh()
    }

    // MARK: Pointer

    /// The pointer went down.
    /// - Parameter isDouble: The second press of a double click.
    func press(at point: CGPoint, isDouble: Bool = false) {
        commitTyping()
        if isPicking { return pick(at: point) }
        if let annotation = selection, let handle = annotation.handles(scale: shot.scale).firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) <= grip }) {
            gesture = .reshaping(handle: handle)
            return
        }
        switch tool {
        case .select:
            guard let hit = sheet.topmost(at: point, scale: shot.scale) else { return selected = nil }
            selected = hit.id
            style = hit.style
            if isDouble, case .text(let origin, let text) = hit.kind {
                // A double click on text opens it for rewriting.
                typing = Typing(origin: origin, id: hit.id, text: text)
                refresh()
            } else {
                gesture = .moving(from: point, original: hit)
            }
        case .text:
            selected = nil
            typing = Typing(origin: point, id: nil, text: "")
        case .step:
            selected = sheet.add(.step(at: point, number: sheet.nextStep), style: style)
            if let annotation = selection { gesture = .moving(from: point, original: annotation) }
            refresh()
        case .arrow, .line, .box, .ellipse, .mark, .hide:
            selected = nil
            travel = 0
            gesture = .drawing(from: point)
        }
    }

    /// The pointer moved with the button down.
    /// - Parameter isConstrained: ⇧ is held: lines keep to eighths of a turn, frames stay square.
    func drag(to point: CGPoint, isConstrained: Bool = false) {
        guard let gesture else { return }
        let others = sheet.annotations.filter { $0.id != selected }.map { $0.frame(scale: shot.scale) } + [CGRect(origin: .zero, size: size)]
        let reach = 6 * shot.scale
        switch gesture {
        case .drawing(let start):
            travel = max(travel, hypot(point.x - start.x, point.y - start.y))
            // Either the hand is kept straight, or what is there pulls a little. Not both.
            let snapped = Snap.settle(point, among: others, within: reach)
            let end = isConstrained ? Self.constrained(point, from: start, isLine: tool == .arrow || tool == .line) : snapped.point
            guides = isConstrained ? [] : snapped.guides
            let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            let kind: Annotation.Kind = switch tool {
            case .arrow: .arrow(from: start, to: end)
            case .line: .line(from: start, to: end)
            case .box: .box(rect)
            case .ellipse: .ellipse(rect)
            case .mark: .highlight(rect)
            default: .redaction(rect)
            }
            draft = Annotation(id: 0, kind: kind, style: style)
        case .moving(let start, let original):
            let moved = original.moved(by: CGSize(width: point.x - start.x, height: point.y - start.y))
            let nudge = Snap.nudge(for: moved.frame(scale: shot.scale), among: others, within: reach)
            guides = nudge.guides
            sheet.replace(moved.moved(by: nudge.offset), isContinuing: true)
        case .reshaping(let handle):
            guard let annotation = selection else { return }
            let snapped = Snap.settle(point, among: others, within: reach)
            guides = snapped.guides
            sheet.replace(annotation.reshaped(handle: handle, to: snapped.point), isContinuing: true)
        }
        refresh()
    }

    /// The pointer was let go.
    func release() {
        // A slip of the hand draws nothing, even if what is there pulled it into something.
        if case .drawing = gesture, let draft, travel >= 6 * shot.scale, draft.isWorthKeeping(scale: shot.scale) {
            selected = sheet.add(draft.kind, style: draft.style)
        }
        draft = nil
        gesture = nil
        guides = []
        sheet.settle()
        refresh()
    }

    /// Keeps a line to eighths of a turn, and a frame square.
    private static func constrained(_ point: CGPoint, from start: CGPoint, isLine: Bool) -> CGPoint {
        let dx = point.x - start.x, dy = point.y - start.y
        if isLine {
            let length = hypot(dx, dy), angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
        }
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
    }

    // MARK: Typing

    func type(_ text: String) {
        typing?.text = text
    }

    /// Turns what was typed into part of the picture. Empty text is nothing, and rewriting a
    /// text to nothing takes it away.
    func commitTyping() {
        guard let typing else { return }
        self.typing = nil
        let text = typing.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = typing.id, var annotation = sheet.annotation(id) {
            if text.isEmpty {
                sheet.remove(id)
                selected = nil
            } else {
                annotation.kind = .text(at: typing.origin, text)
                sheet.replace(annotation)
                sheet.settle()
            }
        } else if !text.isEmpty {
            selected = sheet.add(.text(at: typing.origin, text), style: style)
        }
        refresh()
    }

    func cancelTyping() {
        typing = nil
    }

    // MARK: Changes

    func deleteSelected() {
        guard let selected else { return }
        sheet.remove(selected)
        self.selected = nil
        refresh()
    }

    func undo() {
        commitTyping()
        sheet.undo()
        if selection == nil { selected = nil }
        refresh()
    }

    func redo() {
        sheet.redo()
        refresh()
    }

    /// What is shown while a text is being rewritten leaves that text out: the field stands in for it.
    private func refresh() {
        let hidden = typing?.id
        let shown = (sheet.annotations.filter { $0.id != hidden } + [draft].compactMap { $0 }).map { $0.scaled(by: factor) }
        preview = shown.isEmpty ? base : Composer.render(base, annotations: shown, scale: shot.scale * factor) ?? base
    }

    /// The finished picture at the full size of the capture.
    func rendered() -> CGImage? {
        commitTyping()
        return Composer.render(shot.image, annotations: sheet.annotations, scale: shot.scale, dressing: isDressed ? Dressing() : nil)
    }
}
