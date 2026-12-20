import SwiftUI

/// Shared anatomy of a list row: icon, two lines of text, trailing controls.
public struct ListRow<Icon: View, Trailing: View>: View {
    private let title: String
    private let detail: String
    private let detailTint: Color
    private let detailLines: Int
    private let isLit: Bool
    private let icon: Icon
    private let trailing: Trailing

    @State private var isHovered = false

    /// - Parameter detailLines: More than one lets a long second line wrap and the row grow with it.
    public init(title: String, detail: String, detailTint: Color = Theme.tertiary, detailLines: Int = 1, isLit: Bool = false,
                @ViewBuilder icon: () -> Icon, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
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
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(detailTint).lineLimit(detailLines)
                        .truncationMode(detailLines > 1 ? .tail : .middle).fixedSize(horizontal: false, vertical: true)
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
}

/// The Finder icon of a file or bundle.
public struct FileIcon: View {
    private let path: String

    public init(_ path: String) {
        self.path = path
    }

    public var body: some View {
        Image(nsImage: Icons.icon(for: path)).resizable().interpolation(.high)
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

public struct SectionTitle: View {
    private let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(Theme.tertiary)
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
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

/// A rounded surface that groups what belongs together.
public struct Card<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// One reading on a card: what it is, its value, and whatever shows it best.
public struct Readout<Content: View>: View {
    private let title: String
    private let value: String
    private let content: Content

    public init(title: String, value: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.value = value
        self.content = content()
    }

    public var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.tertiary).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(value).font(.system(size: 19, weight: .light).monospacedDigit()).foregroundStyle(Theme.primary).lineLimit(1).fixedSize()
                }
                content
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A bar that is filled to a share between 0 and 1.
public struct Meter: View {
    private let share: Double
    private let tint: Color

    public init(_ share: Double, tint: Color = Theme.signal) {
        self.share = share
        self.tint = tint
    }

    public var body: some View {
        GeometryReader { box in
            Capsule().fill(Theme.control)
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: max(box.size.width * min(max(share, 0), 1), share > 0 ? 4 : 0))
                }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// A line through values between 0 and 1, oldest on the left.
public struct Sparkline: Shape {
    private let values: [Double]

    public init(_ values: [Double]) {
        self.values = values
    }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1 else { return path }
        for (index, value) in values.enumerated() {
            let point = CGPoint(x: rect.minX + rect.width * CGFloat(index) / CGFloat(values.count - 1),
                                y: rect.maxY - rect.height * CGFloat(min(max(value, 0), 1)))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
