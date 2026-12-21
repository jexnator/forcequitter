import CoreGraphics
import Foundation

/// A colour to draw in: one of a handful that go together, or any other the user mixes or
/// takes out of the picture.
public struct Ink: Equatable, Hashable, Sendable {
    /// Red, green and blue between 0 and 1.
    public let red: Double, green: Double, blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    /// A colour by its place on the wheel (0 is red, a third green, two thirds blue), how much
    /// of it there is, and how light it is. Each between 0 and 1.
    public init(hue: Double, saturation: Double = 1, brightness: Double = 1) {
        let turn = (hue - hue.rounded(.down)) * 6, part = turn - turn.rounded(.down)
        let s = min(max(saturation, 0), 1), v = min(max(brightness, 0), 1)
        let low = v * (1 - s), falling = v * (1 - s * part), rising = v * (1 - s * (1 - part))
        switch Int(turn) % 6 {
        case 0: self.init(red: v, green: rising, blue: low)
        case 1: self.init(red: falling, green: v, blue: low)
        case 2: self.init(red: low, green: v, blue: rising)
        case 3: self.init(red: low, green: falling, blue: v)
        case 4: self.init(red: rising, green: low, blue: v)
        default: self.init(red: v, green: low, blue: falling)
        }
    }

    /// The same colour as wheel, amount and lightness. A grey has no place on the wheel: 0 stands in.
    public var mix: (hue: Double, saturation: Double, brightness: Double) {
        let high = max(red, green, blue), span = high - min(red, green, blue)
        guard span > 0 else { return (0, 0, high) }
        let sixth = switch high {
        case red: ((green - blue) / span).truncatingRemainder(dividingBy: 6)
        case green: (blue - red) / span + 2
        default: (red - green) / span + 4
        }
        return ((sixth < 0 ? sixth + 6 : sixth) / 6, span / high, high)
    }

    // Violet, red, green and blue are as bright as a colour can be and still stand three to
    // one against a white page, which makes them stand as clearly against a dark one: a
    // screenshot can be either. The violet is the app's own, at the lightness that takes.
    public static let violet = Ink(red: 0xA2 / 255, green: 0x59 / 255, blue: 0xFF / 255)
    public static let red = Ink(red: 0xFF / 255, green: 0x41 / 255, blue: 0x36 / 255)
    public static let amber = Ink(red: 0xFF / 255, green: 0xC1 / 255, blue: 0x07 / 255)
    public static let green = Ink(red: 0x17 / 255, green: 0xA5 / 255, blue: 0x52 / 255)
    public static let blue = Ink(red: 0x0A / 255, green: 0x84 / 255, blue: 0xFF / 255)
    public static let black = Ink(red: 0.07, green: 0.07, blue: 0.08)
    public static let white = Ink(red: 1, green: 1, blue: 1)

    /// The colours that are always at hand, with their names.
    public static let presets: [(name: String, ink: Ink)] = [("Violet", .violet), ("Red", .red), ("Amber", .amber), ("Green", .green), ("Blue", .blue),
                                                              ("Black", .black), ("White", .white)]

    public var color: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    /// How bright the eye takes it to be, between 0 and 1.
    public var brightness: Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    /// What is written on top of the colour so that it can be read.
    var contrast: CGColor {
        brightness > 0.6 ? Ink.black.color : Ink.white.color
    }

    /// How much light the colour gives off, between 0 and 1: the measure contrast is counted in.
    public var luminance: Double {
        func light(_ part: Double) -> Double { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
        return 0.2126 * light(red) + 0.7152 * light(green) + 0.0722 * light(blue)
    }

    /// How far apart two amounts of light are for the eye: 1 for none at all, 21 for black on
    /// white. From 3 on, a line shows clearly on its ground.
    public static func contrast(_ one: Double, _ other: Double) -> Double {
        (max(one, other) + 0.05) / (min(one, other) + 0.05)
    }
}

/// The typefaces text can be set in. Every one of them comes with macOS.
public enum Face: String, CaseIterable, Sendable {
    case sans, serif, mono, round, hand, marker

    public var title: String {
        switch self {
        case .sans: "Sans"
        case .serif: "Serif"
        case .mono: "Mono"
        case .round: "Round"
        case .hand: "Hand"
        case .marker: "Marker"
        }
    }
}

/// How heavy text is set.
public enum Heft: String, CaseIterable, Sendable {
    case light, regular, bold

    public var title: String {
        switch self {
        case .light: "Light"
        case .regular: "Regular"
        case .bold: "Bold"
        }
    }
}

/// How something is drawn.
public struct Style: Equatable, Sendable {
    public var ink: Ink
    /// Width of a line in points. Text and badges grow with it.
    public var width: CGFloat {
        didSet { width = min(max(width, Self.widths.lowerBound), Self.widths.upperBound) }
    }
    public var face: Face
    public var heft: Heft
    public var isItalic: Bool
    public var isUnderlined: Bool
    public var isStruck: Bool

    public static let widths: ClosedRange<CGFloat> = 1...12

    public init(ink: Ink = .violet, width: CGFloat = 3, face: Face = .sans, heft: Heft = .bold, isItalic: Bool = false, isUnderlined: Bool = false,
                isStruck: Bool = false) {
        self.ink = ink
        self.width = min(max(width, Self.widths.lowerBound), Self.widths.upperBound)
        self.face = face
        self.heft = heft
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.isStruck = isStruck
    }

    /// Size of text in points.
    public var textSize: CGFloat { 9 + width * 2.5 }
    /// Radius of a step badge in points.
    public var badgeRadius: CGFloat { 7 + width * 2 }
}

/// Something drawn on top of a capture. All coordinates are pixels of the picture, with the
/// origin at the top left, the way the picture is looked at.
public struct Annotation: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Points from the first point to the second.
        case arrow(from: CGPoint, to: CGPoint)
        case line(from: CGPoint, to: CGPoint)
        /// A frame around something.
        case box(CGRect)
        case ellipse(CGRect)
        /// A numbered badge, for instructions that go step by step.
        case step(at: CGPoint, number: Int)
        /// A few words, with their top left corner at the point.
        case text(at: CGPoint, String)
        /// Makes what lies under it unreadable. Baked into the pixels, not laid over them.
        case redaction(CGRect)
        /// A stroke of a text marker: see-through, so that what it marks stays readable.
        case highlight(CGRect)
    }

    /// How much of its colour a text marker lays over what it marks.
    public static let highlightStrength: CGFloat = 0.38

    /// Whether it is a stroke of the text marker. Those lie on the picture like ink on paper,
    /// under everything that is drawn, whenever they were made.
    public var isHighlight: Bool {
        if case .highlight = kind { true } else { false }
    }

    public let id: Int
    public var kind: Kind
    public var style: Style

    public init(id: Int, kind: Kind, style: Style = Style()) {
        self.id = id
        self.kind = kind
        self.style = style
    }

    // MARK: Geometry

    /// The area it covers.
    /// - Parameter scale: Pixels per point of the picture.
    public func frame(scale: CGFloat) -> CGRect {
        switch kind {
        case .arrow(let from, let to), .line(let from, let to):
            return CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
        case .box(let rect), .ellipse(let rect), .redaction(let rect), .highlight(let rect):
            return rect.standardized
        case .step(let center, _):
            let radius = style.badgeRadius * scale
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        case .text(let origin, let text):
            return CGRect(origin: origin, size: Lettering.size(of: text, style: style, scale: scale))
        }
    }

    /// Whether a click at the point means this annotation. Lines and frames are picked on the
    /// line itself, so that what lies inside a frame can still be reached.
    public func isHit(at point: CGPoint, scale: CGFloat) -> Bool {
        let reach = max(style.width / 2, 5) * scale
        switch kind {
        case .arrow(let from, let to), .line(let from, let to):
            return Self.distance(from: point, toSegment: from, to) <= reach
        case .box(let rect):
            let outer = rect.standardized.insetBy(dx: -reach, dy: -reach), inner = rect.standardized.insetBy(dx: reach, dy: reach)
            return outer.contains(point) && (inner.isNull || inner.width <= 0 || inner.height <= 0 || !inner.contains(point))
        case .ellipse(let rect):
            let box = rect.standardized
            guard box.width > 0, box.height > 0 else { return false }
            // How far out the point lies, where 1 is the ellipse itself.
            let x = (point.x - box.midX) / (box.width / 2), y = (point.y - box.midY) / (box.height / 2)
            let slack = reach / (min(box.width, box.height) / 2)
            return abs(hypot(x, y) - 1) <= slack
        case .step, .text, .redaction, .highlight:
            return frame(scale: scale).contains(point)
        }
    }

    /// The points it can be reshaped at: the two ends of a line, the four corners of a rectangle.
    /// A badge and text have none; they are only moved.
    public func handles(scale: CGFloat) -> [CGPoint] {
        switch kind {
        case .arrow(let from, let to), .line(let from, let to):
            return [from, to]
        case .box(let rect), .ellipse(let rect), .redaction(let rect), .highlight(let rect):
            let box = rect.standardized
            return [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
        case .step, .text:
            return []
        }
    }

    /// The same annotation with one of its handles at another place.
    public func reshaped(handle: Int, to point: CGPoint) -> Annotation {
        var copy = self
        func rect(_ rect: CGRect) -> CGRect {
            let box = rect.standardized
            // The corner across from the one that is dragged stays where it is.
            let corners = [CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY)]
            guard corners.indices.contains(handle) else { return box }
            let anchor = corners[handle]
            return CGRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y), width: abs(point.x - anchor.x), height: abs(point.y - anchor.y))
        }
        switch kind {
        case .arrow(let from, let to): copy.kind = handle == 0 ? .arrow(from: point, to: to) : .arrow(from: from, to: point)
        case .line(let from, let to): copy.kind = handle == 0 ? .line(from: point, to: to) : .line(from: from, to: point)
        case .box(let box): copy.kind = .box(rect(box))
        case .ellipse(let box): copy.kind = .ellipse(rect(box))
        case .redaction(let box): copy.kind = .redaction(rect(box))
        case .highlight(let box): copy.kind = .highlight(rect(box))
        case .step, .text: break
        }
        return copy
    }

    /// The same annotation, moved.
    public func moved(by offset: CGSize) -> Annotation {
        func shift(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + offset.width, y: point.y + offset.height) }
        var copy = self
        switch kind {
        case .arrow(let from, let to): copy.kind = .arrow(from: shift(from), to: shift(to))
        case .line(let from, let to): copy.kind = .line(from: shift(from), to: shift(to))
        case .box(let rect): copy.kind = .box(rect.offsetBy(dx: offset.width, dy: offset.height))
        case .ellipse(let rect): copy.kind = .ellipse(rect.offsetBy(dx: offset.width, dy: offset.height))
        case .redaction(let rect): copy.kind = .redaction(rect.offsetBy(dx: offset.width, dy: offset.height))
        case .highlight(let rect): copy.kind = .highlight(rect.offsetBy(dx: offset.width, dy: offset.height))
        case .step(let center, let number): copy.kind = .step(at: shift(center), number: number)
        case .text(let origin, let text): copy.kind = .text(at: shift(origin), text)
        }
        return copy
    }

    /// The same annotation on a copy of the picture that is `factor` times as large. The editor
    /// draws on a working copy at screen size and saves at full size, with one drawing code for both.
    public func scaled(by factor: CGFloat) -> Annotation {
        func scale(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * factor, y: point.y * factor) }
        func scale(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX * factor, y: rect.minY * factor, width: rect.width * factor, height: rect.height * factor) }
        var copy = self
        switch kind {
        case .arrow(let from, let to): copy.kind = .arrow(from: scale(from), to: scale(to))
        case .line(let from, let to): copy.kind = .line(from: scale(from), to: scale(to))
        case .box(let rect): copy.kind = .box(scale(rect.standardized))
        case .ellipse(let rect): copy.kind = .ellipse(scale(rect.standardized))
        case .redaction(let rect): copy.kind = .redaction(scale(rect.standardized))
        case .highlight(let rect): copy.kind = .highlight(scale(rect.standardized))
        case .step(let center, let number): copy.kind = .step(at: scale(center), number: number)
        case .text(let origin, let text): copy.kind = .text(at: scale(origin), text)
        }
        return copy
    }

    /// Whether there is enough of it to keep: a slip of the hand draws nothing.
    public func isWorthKeeping(scale: CGFloat) -> Bool {
        switch kind {
        case .arrow(let from, let to), .line(let from, let to): hypot(to.x - from.x, to.y - from.y) >= 6 * scale
        case .box(let rect), .ellipse(let rect), .redaction(let rect), .highlight(let rect): rect.standardized.width >= 6 * scale && rect.standardized.height >= 6 * scale
        case .step: true
        case .text(_, let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func distance(from point: CGPoint, toSegment start: CGPoint, _ end: CGPoint) -> CGFloat {
        let dx = end.x - start.x, dy = end.y - start.y, length = dx * dx + dy * dy
        guard length > 0 else { return hypot(point.x - start.x, point.y - start.y) }
        let along = min(max(((point.x - start.x) * dx + (point.y - start.y) * dy) / length, 0), 1)
        return hypot(point.x - (start.x + along * dx), point.y - (start.y + along * dy))
    }
}

/// How the finished picture is dressed up for a document or a chat.
public struct Dressing: Equatable, Sendable {
    /// Space around the capture, in points.
    public var padding: CGFloat
    /// Rounds the corners of the capture, in points.
    public var corner: CGFloat
    public var hasShadow: Bool

    public init(padding: CGFloat = 56, corner: CGFloat = 12, hasShadow: Bool = true) {
        self.padding = padding
        self.corner = corner
        self.hasShadow = hasShadow
    }
}
