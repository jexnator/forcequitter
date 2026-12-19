import SwiftUI

/// Round, glass-like button as in the Claude app: flat fill with a hairline of rim light.
struct Orb<Glyph: View>: View {
    let label: String
    var size: CGFloat = 40
    var fill = Theme.chrome
    var tint = Theme.primary
    let action: () -> Void
    @ViewBuilder let glyph: Glyph

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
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

extension Orb where Glyph == Image {
    init(_ symbol: String, label: String, size: CGFloat = 40, fill: Color = Theme.chrome, tint: Color = Theme.primary,
         action: @escaping () -> Void) {
        self.init(label: label, size: size, fill: fill, tint: tint, action: action) { Image(systemName: symbol) }
    }
}

/// Gives every custom button the same quick, physical press.
struct Pressable: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The two uneven lines of the Claude menu button.
struct MenuGlyph: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Capsule().frame(width: 17, height: 2)
            Capsule().frame(width: 11, height: 2)
        }
    }
}

/// Selection state of a row: empty ring, filled tick, or a lock for what must not be ended.
struct Tick: View {
    let isOn: Bool
    let isLocked: Bool

    var body: some View {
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
struct Tag: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.tertiary)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(Theme.tertiary.opacity(0.4), lineWidth: 1))
    }
}
