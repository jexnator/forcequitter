import AppKit
import SwiftUI

/// The Forcequitter mark is a kill switch: a button shaped like a stop sign, carrying a power symbol
/// cut from the same octagon. One geometry serves the panel, the menu bar and the app icon.
public struct Mark: View {
    public init() {}

    public var body: some View {
        Plate().fill(Theme.signal).overlay(Symbol().fill(Theme.onSignal))
    }

    /// The button: a regular octagon, flat side up.
    public struct Plate: Shape {
        public init() {}

        public func path(in rect: CGRect) -> Path {
            Mark.polygon(Mark.octagon(apothem: min(rect.width, rect.height) / 2), in: rect)
        }
    }

    /// The power symbol: an octagon ring left open at the top, and the bar through the opening.
    /// Built from exact corner points, so it looks the same at 16 and at 1024 pixels.
    public struct Symbol: Shape {
        public init() {}

        public func path(in rect: CGRect) -> Path {
            let half = min(rect.width, rect.height) / 2
            let apothem = half * 0.54, weight = half * 0.22
            let corner = apothem * tan(.pi / 8)
            // The ring ends on the upper diagonal edges, cut square to them.
            let end = (x: corner + 0.36 * (apothem - corner), y: -apothem + 0.36 * (apothem - corner))
            let cut = weight / 2 * 0.5.squareRoot()
            let sides = Mark.octagon(apothem: apothem)[1...6]
            let outer = sides.map { (x: $0.x * (apothem + weight / 2) / apothem, y: $0.y * (apothem + weight / 2) / apothem) }
            let inner = sides.map { (x: $0.x * (apothem - weight / 2) / apothem, y: $0.y * (apothem - weight / 2) / apothem) }
            let ring = [(x: end.x + cut, y: end.y - cut)] + outer + [(x: -end.x - cut, y: end.y - cut), (x: -end.x + cut, y: end.y + cut)]
                + inner.reversed() + [(x: end.x - cut, y: end.y + cut)]
            var path = Mark.polygon(ring, in: rect)
            path.addRect(CGRect(x: rect.midX - weight / 2, y: rect.midY - half * 0.8, width: weight, height: half * 0.78))
            return path
        }
    }

    /// Corner points of a flat-topped octagon around the origin, clockwise from the right end of the top edge.
    private nonisolated static func octagon(apothem: CGFloat) -> [(x: CGFloat, y: CGFloat)] {
        let corner = apothem * tan(.pi / 8)
        return [(corner, -apothem), (apothem, -corner), (apothem, corner), (corner, apothem),
                (-corner, apothem), (-apothem, corner), (-apothem, -corner), (-corner, -apothem)]
    }

    private nonisolated static func polygon(_ points: [(x: CGFloat, y: CGFloat)], in rect: CGRect) -> Path {
        var path = Path()
        path.addLines(points.map { CGPoint(x: rect.midX + $0.x, y: rect.midY + $0.y) })
        path.closeSubpath()
        return path
    }

    /// Artwork for the status item. Idle, it is a template silhouette with the symbol left open, so
    /// macOS tints it like every other menu bar icon. Lit, it shows its real colours.
    /// - Parameters:
    ///   - scale: Size of the mark within its frame; animated to make the switch feel pressed.
    ///   - busyOnDark: Given while something is active: whether the menu bar is a dark one. The mark
    ///     then carries a dot in the signal colour where its plate has a corner cut off. A picture
    ///     with a colour in it is no template any more, so it brings the ink along.
    @MainActor public static func statusImage(lit: Bool, scale: CGFloat = 1, busyOnDark: Bool? = nil) -> NSImage {
        let signal = NSColor(Theme.signal), ink = NSColor(Theme.onSignal), busyOnDark = lit ? nil : busyOnDark
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let frame = rect.insetBy(dx: rect.width / 2 - 8 * scale, dy: rect.height / 2 - 8 * scale)
            let plate = Plate().path(in: frame).cgPath, symbol = Symbol().path(in: frame).cgPath
            if lit {
                context.addPath(plate)
                context.setFillColor(signal.cgColor)
                context.fillPath()
                context.addPath(symbol)
                context.setFillColor(ink.cgColor)
                context.fillPath()
            } else {
                // Even-odd turns the symbol into a hole in the plate.
                context.addPath(plate)
                context.addPath(symbol)
                if let busyOnDark { context.setFillColor(NSColor(Theme.menuBarInk(isDark: busyOnDark)).cgColor) }
                context.fillPath(using: .evenOdd)
            }
            if let busyOnDark {
                let dot = CGRect(x: rect.maxX - 5, y: rect.minY, width: 5, height: 5)
                // A gap around it, or it would grow together with the plate. It ends before the symbol.
                context.setBlendMode(.clear)
                context.fillEllipse(in: dot.insetBy(dx: -1, dy: -1))
                context.setBlendMode(.normal)
                context.setFillColor(NSColor(Theme.menuBarSignal(isDark: busyOnDark)).cgColor)
                context.fillEllipse(in: dot)
            }
            return true
        }
        image.isTemplate = !lit && busyOnDark == nil
        image.accessibilityDescription = "Forcequitter"
        return image
    }
}
