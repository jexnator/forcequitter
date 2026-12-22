import SwiftUI

/// Shared anatomy of a list row: icon, two lines of text, trailing controls.
public struct ListRow<Icon: View, Trailing: View>: View {
    private let title: String
    private let detail: String
    private let shorter: [String]
    private let detailTint: Color
    private let detailLines: Int
    private let isLit: Bool
    private let icon: Icon
    private let trailing: Trailing

    @State private var isHovered = false

    /// - Parameters:
    ///   - shorter: What the second line falls back to where it does not fit, the longest first.
    ///   - detailLines: More than one lets a long second line wrap and the row grow with it.
    public init(title: String, detail: String, shorter: [String] = [], detailTint: Color = Theme.tertiary, detailLines: Int = 1, isLit: Bool = false,
                @ViewBuilder icon: () -> Icon, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.shorter = shorter
        self.detailTint = detailTint
        self.detailLines = detailLines
        self.isLit = isLit
        self.icon = icon()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: 11) {
            icon.frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1)
                if !shorter.isEmpty {
                    // Told apart by their place: two that read the same would end the app.
                    ViewThatFits(in: .horizontal) { ForEach(Array(([detail] + shorter).enumerated()), id: \.offset) { line($0.element) } }
                } else if !detail.isEmpty {
                    line(detail)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 10)
        .padding(.vertical, detailLines > 1 ? 7 : 0)
        .frame(minHeight: 48)
        .background(isLit || isHovered ? Theme.highlight : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private func line(_ text: String) -> some View {
        Text(detailLines > 1 ? text.holdingUnits : text).font(.system(size: 11.5)).foregroundStyle(detailTint).lineLimit(detailLines)
            .truncationMode(detailLines > 1 ? .tail : .middle).fixedSize(horizontal: false, vertical: true)
    }
}

/// The Finder icon of a file or bundle, or a sign on a tile for a bare executable. In any size.
public struct FileIcon: View {
    private let path: String

    public init(_ path: String) {
        self.path = path
    }

    public var body: some View {
        if let icon = Icons.icon(for: path) {
            Image(nsImage: icon).resizable().interpolation(.high)
        } else {
            GeometryReader { box in
                let side = min(box.size.width, box.size.height)
                Text(Image(systemName: Icons.sign(for: path)))
                    .font(.system(size: side * 0.45, weight: .medium))
                    .foregroundStyle(Theme.primary)
                    .frame(width: side, height: side)
                    .background(Theme.control, in: RoundedRectangle(cornerRadius: side * 0.3, style: .continuous))
            }
        }
    }
}

/// An SF Symbol on a small tile, for rows that have no icon of their own.
public struct SymbolIcon: View {
    private let symbol: String

    public init(_ symbol: String) {
        self.symbol = symbol
    }

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.primary)
            .frame(width: 30, height: 30)
            .background(Theme.control, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// A display in small with the part a window takes filled in, in the box of a row icon.
public struct ShareIcon: View {
    private let share: CGRect

    public init(_ share: CGRect) {
        self.share = share
    }

    public var body: some View {
        TileGlyph(share: share, size: CGSize(width: 20, height: 14))
            .frame(width: 30, height: 30)
            .background(Theme.control, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// A display in small: with the part a place takes filled in, or with a sign in it.
public struct TileGlyph: View {
    private let share: CGRect?
    private let sign: String?
    private let size: CGSize

    /// - Parameter share: The part, in shares of the display's width and height.
    public init(share: CGRect, size: CGSize = CGSize(width: 28, height: 19)) {
        self.share = share
        sign = nil
        self.size = size
    }

    /// - Parameter sign: An SF Symbol, drawn in the middle.
    public init(sign: String, size: CGSize = CGSize(width: 28, height: 19)) {
        share = nil
        self.sign = sign
        self.size = size
    }

    public var body: some View {
        let corner = size.height / 4.75, inset = size.height / 7.6
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Theme.control)
            RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Theme.tertiary.opacity(0.5), lineWidth: 1)
            if let share {
                let room = CGSize(width: size.width - 2 * inset, height: size.height - 2 * inset)
                RoundedRectangle(cornerRadius: corner / 2, style: .continuous)
                    .fill(Theme.accent)
                    .frame(width: max(room.width * share.width - 1, 2), height: max(room.height * share.height - 1, 2))
                    .offset(x: inset + 0.5 + room.width * share.minX, y: inset + 0.5 + room.height * share.minY)
            }
            if let sign {
                Image(systemName: sign)
                    .font(.system(size: size.height * 0.5, weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

/// The heading of a part of a list, with room at its far end for what concerns all of it.
public struct SectionTitle<Trailing: View>: View {
    private let title: String
    private let trailing: Trailing

    public init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(Theme.tertiary)
                .accessibilityAddTraits(.isHeader)
            if Trailing.self != EmptyView.self {
                Spacer(minLength: 8)
                trailing
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }
}

extension SectionTitle where Trailing == EmptyView {
    public init(_ title: String) {
        self.init(title) {}
    }
}

/// What a list is sorted by, small enough to stand in its heading: a click on a word sorts by it.
public struct SortKeys<Value: Hashable>: View {
    private let keys: [(value: Value, title: String)]
    private let selection: Value
    private let onSelect: (Value) -> Void

    public init(_ keys: [(Value, String)], selection: Value, onSelect: @escaping (Value) -> Void) {
        self.keys = keys.map { (value: $0.0, title: $0.1) }
        self.selection = selection
        self.onSelect = onSelect
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(keys, id: \.value) { key in
                let isOn = key.value == selection
                Button { onSelect(key.value) } label: {
                    Text(key.title)
                        .font(.system(size: 11, weight: isOn ? .semibold : .medium))
                        .foregroundStyle(isOn ? Theme.primary : Theme.tertiary)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(isOn ? Theme.control : .clear, in: Capsule(style: .circular))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyTarget(activate: { onSelect(key.value) })
                .help("Sort by \(key.title.lowercased())")
                .accessibilityLabel("Sort by \(key.title.lowercased())")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .fixedSize()
        // The words stand on the line of the title without making it any taller.
        .padding(.vertical, -4)
    }
}

/// What a list says when it has nothing to show.
public struct EmptyState: View {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(Theme.display(17))
            .foregroundStyle(Theme.tertiary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The way through something that is done once, the same in every module: a sign, what it is
/// about, why, and the steps in order.
public struct GuideCard: View {
    private let symbol: String
    private let title: String
    private let subtitle: String?
    private let text: String?
    private let steps: [String]

    public init(symbol: String, title: String, subtitle: String? = nil, text: String? = nil, steps: [String]) {
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.text = text
        self.steps = steps
    }

    public var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 11) {
                    SymbolIcon(symbol)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary)
                        if let subtitle { Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary) }
                    }
                }
                if let text {
                    Text(text.holdingUnits)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Text("\(index + 1)").font(.system(size: 10.5, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.secondary)
                                .frame(width: 19, height: 19).background(Theme.control, in: Circle())
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                            Text(step).font(.system(size: 12.5)).foregroundStyle(Theme.primary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(4)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A rounded surface that groups what belongs together.
public struct Card<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .padding(10)
            // Next to a taller card it grows with it, see `CardRow`.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// Cards side by side, all as tall as the tallest.
public struct CardRow<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        HStack(spacing: 8) { content }.fixedSize(horizontal: false, vertical: true)
    }
}

/// One reading on a card: what it is, its value, and whatever shows it best.
public struct Readout<Content: View>: View {
    private let title: String
    private let value: String
    private let way: (@MainActor () -> Void)?
    private let content: Content

    /// - Parameter way: Leads to where more is known about it. The whole card is the button then.
    public init(title: String, value: String, way: (@MainActor () -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.value = value
        self.way = way
        self.content = content()
    }

    public var body: some View {
        if let way {
            Button(action: way) { card.contentShape(Rectangle()) }.buttonStyle(Pressable()).keyTarget(.rounded(16), activate: way)
        } else {
            card
        }
    }

    private var card: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.tertiary).lineLimit(1)
                    if way != nil { Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold)).foregroundStyle(Theme.tertiary) }
                    Spacer(minLength: 4)
                    Text(value).font(.system(size: 19, weight: .light).monospacedDigit()).foregroundStyle(Theme.primary).lineLimit(1).fixedSize()
                }
                content
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A bar that is filled to a share between 0 and 1, and after it, if asked, to a second share
/// in a quieter tone.
public struct Meter: View {
    private let share: Double
    private let tint: Color
    private let rest: Double

    /// - Parameter rest: A second share that follows the first, such as what others take of a disk.
    public init(_ share: Double, tint: Color = Theme.signal, then rest: Double = 0) {
        self.share = share
        self.tint = tint
        self.rest = rest
    }

    public var body: some View {
        GeometryReader { box in
            let first = min(max(share, 0), 1), second = min(max(rest, 0), 1 - first)
            Capsule(style: .circular).fill(Theme.control)
                .overlay(alignment: .leading) {
                    if second > 0 {
                        Capsule(style: .circular).fill(Theme.tertiary.opacity(0.45)).frame(width: max(box.size.width * (first + second), 4))
                    }
                }
                .overlay(alignment: .leading) {
                    Capsule(style: .circular).fill(tint).frame(width: max(box.size.width * first, first > 0 ? 4 : 0))
                }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// A ring filled to shares of the whole, one after the other from the top on, with room for a
/// reading in its middle. What is left of it is empty.
public struct Ring<Center: View>: View {
    private let shares: [(share: Double, tint: Color)]
    private let width: CGFloat
    private let center: Center

    /// - Parameter shares: Each between 0 and 1, together at most 1. One that is nothing keeps its
    ///   place in the order, so that the others stay the same arcs while it grows or shrinks.
    public init(_ shares: [(share: Double, tint: Color)], width: CGFloat = 10, @ViewBuilder center: () -> Center) {
        self.shares = shares
        self.width = width
        self.center = center()
    }

    public var body: some View {
        ZStack {
            Circle().strokeBorder(Theme.control, lineWidth: width)
            ForEach(Array(arcs.enumerated()), id: \.offset) { _, arc in
                Circle().inset(by: width / 2).trim(from: arc.from, to: arc.to).stroke(arc.tint, lineWidth: width).rotationEffect(.degrees(-90))
            }
            center
        }
        .accessibilityElement(children: .combine)
    }

    /// Each share as a part of the way round. A small one is still seen, and a hair of space
    /// keeps neighbours apart.
    private var arcs: [(from: Double, to: Double, tint: Color)] {
        var start = 0.0
        return shares.map { part in
            let length = part.share > 0 ? max(part.share, 0.008) : 0, from = min(start, 1), to = min(start + length, 1)
            start = to
            return (from, max(to - (length > 0 ? 0.004 : 0), from), part.tint)
        }
    }
}

/// A line through values between 0 and 1, oldest on the left.
public struct Sparkline: Shape {
    private let values: [Double]
    private let room: Int

    /// - Parameter room: How many values the whole width stands for. The latest one is always at
    ///   the right edge, so that a line which has only begun does not pass for a long one.
    public init(_ values: [Double], room: Int = 0) {
        self.values = values
        self.room = max(room, values.count)
    }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1 else { return path }
        for (index, value) in values.enumerated() {
            let point = CGPoint(x: rect.maxX - rect.width * CGFloat(values.count - 1 - index) / CGFloat(room - 1),
                                y: rect.maxY - rect.height * CGFloat(min(max(value, 0), 1)))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
