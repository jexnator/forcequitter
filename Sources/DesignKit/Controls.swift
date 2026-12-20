import SwiftUI

/// Round, glass-like button as in the Claude app: flat fill with a hairline of rim light.
public struct Orb<Glyph: View>: View {
    private let label: String
    private let size: CGFloat
    private let fill: Color
    private let tint: Color
    private let action: () -> Void
    private let glyph: Glyph

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    public init(label: String, size: CGFloat = 40, fill: Color = Theme.chrome, tint: Color = Theme.primary,
                action: @escaping () -> Void, @ViewBuilder glyph: () -> Glyph) {
        self.label = label
        self.size = size
        self.fill = fill
        self.tint = tint
        self.action = action
        self.glyph = glyph()
    }

    public var body: some View {
        Button(action: action) {
            glyph
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(fill, in: Circle())
                .overlay(Circle().strokeBorder(Theme.rim, lineWidth: 1))
                .brightness(isHovered && isEnabled ? 0.07 : 0)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Circle())
        }
        .buttonStyle(Pressable())
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

public extension Orb where Glyph == Image {
    init(_ symbol: String, label: String, size: CGFloat = 40, fill: Color = Theme.chrome, tint: Color = Theme.primary,
         action: @escaping () -> Void) {
        self.init(label: label, size: size, fill: fill, tint: tint, action: action) { Image(systemName: symbol) }
    }
}

/// Gives every custom button the same quick, physical press.
public struct Pressable: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The two uneven lines of the Claude menu button.
public struct MenuGlyph: View {
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Capsule().frame(width: 17, height: 2)
            Capsule().frame(width: 11, height: 2)
        }
    }
}

/// Selection state of a row: empty ring, filled tick, or a lock for what must not be ended.
public struct Tick: View {
    private let isOn: Bool
    private let isLocked: Bool

    public init(isOn: Bool, isLocked: Bool = false) {
        self.isOn = isOn
        self.isLocked = isLocked
    }

    public var body: some View {
        ZStack {
            if isLocked {
                Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
            } else {
                Circle().strokeBorder(Theme.tertiary.opacity(0.55), lineWidth: 1.5).opacity(isOn ? 0 : 1)
                Circle().fill(Theme.signal).opacity(isOn ? 1 : 0)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.onSignal)
                    .opacity(isOn ? 1 : 0)
            }
        }
        .frame(width: 20, height: 20)
        .animation(.easeOut(duration: 0.12), value: isOn)
    }
}

/// Small label for facts about a row, e.g. that it runs as root.
public struct Tag: View {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.tertiary)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(Theme.tertiary.opacity(0.4), lineWidth: 1))
    }
}

/// A small text button for the trailing edge of a row.
public struct PillButton: View {
    private let title: String
    private let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.primary)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Theme.control, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.rim, lineWidth: 1))
        }
        .buttonStyle(Pressable())
    }
}

/// The look of an on/off switch. Used with `Toggle`, which keeps its accessibility behaviour.
public struct SwitchStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? Theme.signal : Theme.control)
                .frame(width: 34, height: 20)
                .overlay(Capsule().strokeBorder(Theme.rim, lineWidth: 1))
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 16, height: 16).padding(2).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                }
                .animation(.easeOut(duration: 0.14), value: configuration.isOn)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "on" : "off")
    }
}

/// A key or shortcut, drawn as a key cap.
public struct KeyCap: View {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Theme.tertiary)
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(height: 20)
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.tertiary.opacity(0.45), lineWidth: 1))
    }
}
