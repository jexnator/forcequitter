import CoreGraphics
import Foundation

/// Something drawn on top of a capture. All coordinates are pixels of the image, with the origin
/// at the top left, the way the picture is looked at.
public struct Annotation: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Points from the first point to the second.
        case arrow(from: CGPoint, to: CGPoint)
        /// A frame around something.
        case box(CGRect)
        /// A numbered badge, for instructions that go step by step.
        case step(at: CGPoint, number: Int)
        /// A few words on a plate, with its top left corner at the point.
        case note(at: CGPoint, text: String)
        /// Makes what lies under it unreadable. Baked into the pixels, not laid over them.
        case redaction(CGRect)
    }

    public let id: Int
    public var kind: Kind

    public init(id: Int, kind: Kind) {
        self.id = id
        self.kind = kind
    }

    /// The area the annotation covers, for picking it with the pointer.
    public func bounds(scale: CGFloat) -> CGRect {
        switch kind {
        case .arrow(let from, let to):
            return CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y)).insetBy(dx: -8 * scale, dy: -8 * scale)
        case .box(let rect), .redaction(let rect):
            return rect.standardized
        case .step(let center, _):
            let radius = Stroke.badge * scale
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        case .note(let origin, let text):
            return CGRect(origin: origin, size: Note.size(of: text, scale: scale))
        }
    }

    /// The same annotation on a copy of the picture that is `factor` times as large. The editor
    /// draws on a working copy at screen size and saves at full size, with one drawing code for both.
    public func scaled(by factor: CGFloat) -> Annotation {
        func scale(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * factor, y: point.y * factor) }
        func scale(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX * factor, y: rect.minY * factor, width: rect.width * factor, height: rect.height * factor) }
        var copy = self
        switch kind {
        case .arrow(let from, let to): copy.kind = .arrow(from: scale(from), to: scale(to))
        case .box(let rect): copy.kind = .box(scale(rect.standardized))
        case .redaction(let rect): copy.kind = .redaction(scale(rect.standardized))
        case .step(let center, let number): copy.kind = .step(at: scale(center), number: number)
        case .note(let origin, let text): copy.kind = .note(at: scale(origin), text: text)
        }
        return copy
    }

    /// The same annotation, moved.
    public func moved(by offset: CGSize) -> Annotation {
        func shift(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + offset.width, y: point.y + offset.height) }
        var copy = self
        switch kind {
        case .arrow(let from, let to): copy.kind = .arrow(from: shift(from), to: shift(to))
        case .box(let rect): copy.kind = .box(rect.offsetBy(dx: offset.width, dy: offset.height))
        case .redaction(let rect): copy.kind = .redaction(rect.offsetBy(dx: offset.width, dy: offset.height))
        case .step(let center, let number): copy.kind = .step(at: shift(center), number: number)
        case .note(let origin, let text): copy.kind = .note(at: shift(origin), text: text)
        }
        return copy
    }
}

/// Measures of what is drawn, in points at a scale of one. A capture of a Retina screen has two
/// pixels per point, and everything drawn on it is scaled with it, so it looks the same on both.
enum Stroke {
    static let line: CGFloat = 3
    static let head: CGFloat = 16
    static let badge: CGFloat = 13
    static let text: CGFloat = 14
    static let corner: CGFloat = 6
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
