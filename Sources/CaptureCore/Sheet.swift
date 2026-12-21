import CoreGraphics
import Foundation

/// Everything drawn on one capture, with the way back and forth through its changes.
public struct Sheet: Equatable, Sendable {
    public private(set) var annotations: [Annotation] = []
    private var past: [[Annotation]] = []
    private var future: [[Annotation]] = []
    private var nextID = 1
    /// A drag is one change, however many steps it takes.
    private var isMidChange = false

    public init() {}

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    /// The number the next step badge gets: one more than the highest that is there.
    public var nextStep: Int {
        (annotations.compactMap { if case .step(_, let number) = $0.kind { number } else { nil } }.max() ?? 0) + 1
    }

    public func annotation(_ id: Annotation.ID?) -> Annotation? {
        annotations.first { $0.id == id }
    }

    /// The annotation a click at the point means: the one that lies on top there. That is the
    /// one drawn last, except that a highlight lies under everything else.
    public func topmost(at point: CGPoint, scale: CGFloat) -> Annotation? {
        annotations.last { !$0.isHighlight && $0.isHit(at: point, scale: scale) } ?? annotations.last { $0.isHit(at: point, scale: scale) }
    }

    /// Adds something new and returns its name.
    @discardableResult
    public mutating func add(_ kind: Annotation.Kind, style: Style) -> Annotation.ID {
        remember()
        let annotation = Annotation(id: nextID, kind: kind, style: style)
        nextID += 1
        annotations.append(annotation)
        return annotation.id
    }

    /// Puts a changed annotation in the place of the one with the same name.
    /// - Parameter isContinuing: True for every step of a drag but the first, so that the whole
    ///   drag is undone in one go.
    public mutating func replace(_ annotation: Annotation, isContinuing: Bool = false) {
        guard let index = annotations.firstIndex(where: { $0.id == annotation.id }), annotations[index] != annotation else { return }
        if !(isContinuing && isMidChange) { remember() }
        isMidChange = true
        annotations[index] = annotation
    }

    /// The drag is over; the next change is a new one.
    public mutating func settle() {
        isMidChange = false
    }

    public mutating func remove(_ id: Annotation.ID) {
        guard annotations.contains(where: { $0.id == id }) else { return }
        remember()
        annotations.removeAll { $0.id == id }
    }

    public mutating func undo() {
        guard let before = past.popLast() else { return }
        future.append(annotations)
        annotations = before
        isMidChange = false
    }

    public mutating func redo() {
        guard let after = future.popLast() else { return }
        past.append(annotations)
        annotations = after
        isMidChange = false
    }

    private mutating func remember() {
        past.append(annotations)
        // A hundred steps back is more than anyone walks; the rest would only hold memory.
        if past.count > 100 { past.removeFirst(past.count - 100) }
        future = []
        isMidChange = false
    }
}

/// Lets what is being moved fall into line with what is already there: edge to edge, middle to
/// middle. A small pull, only within a few points, so that it helps and never fights.
public enum Snap {
    /// A line shown while something is lined up along it.
    public struct Guide: Equatable, Sendable {
        public let isVertical: Bool
        /// Where the line runs: x for a vertical one, y for a horizontal one.
        public let position: CGFloat

        public init(isVertical: Bool, position: CGFloat) {
            self.isVertical = isVertical
            self.position = position
        }
    }

    /// How far to nudge a rectangle so that it lines up, and the lines it then lies on.
    public static func nudge(for rect: CGRect, among others: [CGRect], within reach: CGFloat) -> (offset: CGSize, guides: [Guide]) {
        let x = pull([rect.minX, rect.midX, rect.maxX], to: others.flatMap { [$0.minX, $0.midX, $0.maxX] }, within: reach)
        let y = pull([rect.minY, rect.midY, rect.maxY], to: others.flatMap { [$0.minY, $0.midY, $0.maxY] }, within: reach)
        return (CGSize(width: x?.shift ?? 0, height: y?.shift ?? 0),
                [x.map { Guide(isVertical: true, position: $0.line) }, y.map { Guide(isVertical: false, position: $0.line) }].compactMap { $0 })
    }

    /// The same for a single point that is being dragged, such as the end of an arrow.
    public static func settle(_ point: CGPoint, among others: [CGRect], within reach: CGFloat) -> (point: CGPoint, guides: [Guide]) {
        let x = pull([point.x], to: others.flatMap { [$0.minX, $0.midX, $0.maxX] }, within: reach)
        let y = pull([point.y], to: others.flatMap { [$0.minY, $0.midY, $0.maxY] }, within: reach)
        return (CGPoint(x: point.x + (x?.shift ?? 0), y: point.y + (y?.shift ?? 0)),
                [x.map { Guide(isVertical: true, position: $0.line) }, y.map { Guide(isVertical: false, position: $0.line) }].compactMap { $0 })
    }

    /// The smallest shift that brings one of the moving positions onto one of the fixed ones.
    private static func pull(_ moving: [CGFloat], to fixed: [CGFloat], within reach: CGFloat) -> (shift: CGFloat, line: CGFloat)? {
        var best: (shift: CGFloat, line: CGFloat)?
        for position in moving {
            for line in fixed where abs(line - position) <= reach && abs(line - position) < abs(best?.shift ?? .infinity) {
                best = (line - position, line)
            }
        }
        return best
    }
}
