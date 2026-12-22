import CoreGraphics
import Foundation

/// A place a window can be sent to on its display.
public enum Tile: String, CaseIterable, Codable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case firstThird, centerThird, lastThird, firstTwoThirds, lastTwoThirds
    case maximize, center

    public var title: String {
        switch self {
        case .leftHalf: "Left half"
        case .rightHalf: "Right half"
        case .topHalf: "Top half"
        case .bottomHalf: "Bottom half"
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        case .firstThird: "First third"
        case .centerThird: "Middle third"
        case .lastThird: "Last third"
        case .firstTwoThirds: "First two thirds"
        case .lastTwoThirds: "Last two thirds"
        case .maximize: "Fill the display"
        case .center: "Centre"
        }
    }

    /// The part of the display it takes, as shares of the part windows may use. Nil for the one
    /// that keeps the window's size.
    /// - Parameter isUpright: The display is taller than wide: thirds are then rows, not columns.
    public func share(isUpright: Bool) -> CGRect? {
        func third(_ start: CGFloat, _ length: CGFloat) -> CGRect {
            isUpright ? CGRect(x: 0, y: start, width: 1, height: length) : CGRect(x: start, y: 0, width: length, height: 1)
        }
        switch self {
        case .leftHalf: return CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf: return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .topHalf: return CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .bottomHalf: return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .topLeft: return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRight: return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft: return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight: return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .firstThird: return third(0, 1.0 / 3)
        case .centerThird: return third(1.0 / 3, 1.0 / 3)
        case .lastThird: return third(2.0 / 3, 1.0 / 3)
        case .firstTwoThirds: return third(0, 2.0 / 3)
        case .lastTwoThirds: return third(1.0 / 3, 2.0 / 3)
        case .maximize: return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .center: return nil
        }
    }

    /// What pressing the same key again leads to: a half becomes two thirds, then one third,
    /// then a half again. Only the two halves side by side have such a round.
    public var round: [Tile] {
        switch self {
        case .leftHalf: [.leftHalf, .firstTwoThirds, .firstThird]
        case .rightHalf: [.rightHalf, .lastTwoThirds, .lastThird]
        default: [self]
        }
    }

    /// Where a window goes when the tile is asked for. A window that already is where the tile
    /// puts it moves on to the next of its round.
    public func next(in visible: CGRect, window: CGRect) -> CGRect {
        let round = visible.height > visible.width ? [self] : self.round
        let frames = round.map { $0.frame(in: visible, window: window) }
        guard let index = frames.firstIndex(where: { Arranger.isSame($0, window) }) else { return frames[0] }
        return frames[(index + 1) % frames.count]
    }

    /// Where a window goes.
    /// - Parameters:
    ///   - visible: The part of its display windows may use.
    ///   - window: Where the window is now; only its size counts, and only for the centre.
    public func frame(in visible: CGRect, window: CGRect) -> CGRect {
        guard let share = share(isUpright: visible.height > visible.width) else {
            // The centre keeps the size, cut down to what the display has room for.
            let size = CGSize(width: min(window.width, visible.width), height: min(window.height, visible.height))
            return CGRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        }
        return Arranger.place(share, in: visible)
    }
}
