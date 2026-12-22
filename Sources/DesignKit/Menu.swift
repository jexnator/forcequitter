import SwiftUI

/// One thing that can be done with the row a menu unfolds under.
public struct Option: Identifiable {
    public let id: String
    let symbol: String
    /// A file or an app whose own icon stands in for the symbol.
    let file: String?
    let title: String
    /// A word at the far end: where it leads, what it stands at.
    let note: String?
    let help: String?
    /// It takes something away, which its symbol says in the accent.
    let isGrave: Bool
    /// Something that is on or off, with a switch at the far end. Nil for one that is done once.
    let isOn: Bool?
    let action: () -> Void

    /// - Parameter id: Tells lines apart that may read the same.
    public init(_ title: String, symbol: String = "", file: String? = nil, id: String? = nil, note: String? = nil, help: String? = nil,
                isGrave: Bool = false, isOn: Bool? = nil, action: @escaping () -> Void) {
        self.id = id ?? title
        self.title = title
        self.symbol = symbol
        self.file = file
        self.note = note
        self.help = help
        self.isGrave = isGrave
        self.isOn = isOn
        self.action = action
    }
}

/// What can be done with the row above it, unfolded as a menu: one line per choice, a symbol in
/// front and what it does beside it. The arrow keys walk through the lines like through any
/// other control.
public struct OptionMenu: View {
    private let choices: [Option]
    private let columns: Int

    /// - Parameter columns: Two put the lines side by side, where there is little room below
    ///   the row; what a line says at its far end then moves into its tooltip.
    public init(_ choices: [Option], columns: Int = 1) {
        self.choices = choices
        self.columns = max(columns, 1)
    }

    public var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: columns), spacing: 1) {
            ForEach(choices) { Line(choice: $0, isNarrow: columns > 1) }
        }
        .padding(4)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private struct Line: View {
        let choice: Option
        /// It shares its row with another line: there is no room for a word at the far end.
        let isNarrow: Bool

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            Button(action: choice.action) {
                HStack(spacing: 10) {
                    if let file = choice.file {
                        FileIcon(file).frame(width: 18, height: 18)
                    } else {
                        Image(systemName: choice.symbol)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(choice.isGrave ? Theme.accent : Theme.secondary)
                            .frame(width: 18)
                    }
                    Text(choice.title).font(.system(size: 13)).foregroundStyle(Theme.primary).lineLimit(1)
                    Spacer(minLength: isNarrow ? 0 : 10)
                    if let note = choice.note, !isNarrow {
                        Text(note).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.tertiary).lineLimit(1).truncationMode(.middle)
                    }
                    if let isOn = choice.isOn { SwitchGlyph(isOn: isOn) }
                }
                .padding(.horizontal, 9)
                // Side by side the lines stand where room is short: a little closer together.
                .frame(height: isNarrow ? 28 : 30)
                .background(isHovered ? Theme.highlight : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.4)
            }
            .buttonStyle(Pressable())
            .onHover { isHovered = $0 }
            .keyTarget(.rounded(8), activate: choice.action)
            .help(choice.help ?? (isNarrow ? choice.note ?? "" : ""))
            .accessibilityAddTraits(choice.isOn == nil ? [] : .isToggle)
            .accessibilityValue(choice.isOn.map { $0 ? "on" : "off" } ?? choice.note ?? "")
        }
    }
}

/// The sign at the end of a row that a click unfolds a menu under: down while it is folded,
/// up while it is open.
public struct UnfoldMark: View {
    private let isOpen: Bool

    public init(isOpen: Bool) {
        self.isOpen = isOpen
    }

    public var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Theme.tertiary)
            .rotationEffect(.degrees(isOpen ? 180 : 0))
            .frame(width: 12)
            .accessibilityHidden(true)
    }
}
