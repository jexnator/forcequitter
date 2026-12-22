import CoreGraphics
import DesignKit
import SwiftUI

/// The displays as they stand on the desk, small enough for a row: a click takes the one that is
/// meant, without reading a list of names.
struct DisplayMap: View {
    let displays: [DisplayChoice]
    /// What a click does to a display, for its tooltip.
    let verb: String
    let onHover: (DisplayChoice?) -> Void
    let onPick: (DisplayChoice) -> Void

    /// Leaves the row enough room to say the name of a display in full.
    private static let room = CGSize(width: 102, height: 40)

    var body: some View {
        let plan = Self.plan(of: displays.map(\.frame), in: Self.room)
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(displays, plan.spots)), id: \.0.id) { display, spot in
                // A hair apart, so that two displays side by side read as two.
                Screen(name: display.name, verb: verb, size: spot.insetBy(dx: 1, dy: 1).size, onHover: { onHover($0 ? display : nil) }) { onPick(display) }
                    .offset(x: spot.minX + 1, y: spot.minY + 1)
            }
        }
        .frame(width: plan.size.width, height: plan.size.height, alignment: .topLeading)
    }

    /// Puts rectangles into a room on one scale, and says how much of the room they take.
    /// Displays that do not say where they stand go side by side.
    static func plan(of frames: [CGRect], in room: CGSize) -> (size: CGSize, spots: [CGRect]) {
        let frames = frames.contains(where: \.isEmpty) ? frames.indices.map { CGRect(x: $0 * 16, y: 0, width: 16, height: 10) } : frames
        let whole = frames.reduce(CGRect.null) { $0.union($1) }
        guard !whole.isNull, !whole.isEmpty else { return (.zero, []) }
        let scale = min(room.width / whole.width, room.height / whole.height)
        return (CGSize(width: whole.width * scale, height: whole.height * scale), frames.map {
            CGRect(x: ($0.minX - whole.minX) * scale, y: ($0.minY - whole.minY) * scale, width: $0.width * scale, height: $0.height * scale)
        })
    }

    private struct Screen: View {
        let name: String
        let verb: String
        let size: CGSize
        let onHover: (Bool) -> Void
        let action: () -> Void

        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
            Button(action: action) {
                shape.fill(isHovered ? Theme.accent.opacity(0.24) : Theme.control)
                    .overlay { shape.strokeBorder(isHovered ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.rim), lineWidth: 1) }
                    .frame(width: max(size.width, 4), height: max(size.height, 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(Pressable())
            .onHover {
                isHovered = $0
                onHover($0)
            }
            .keyTarget(.rounded(8), activate: action)
            .help("\(verb) \(name)")
            .accessibilityLabel("\(verb) \(name)")
        }
    }
}
