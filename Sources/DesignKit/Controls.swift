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

public extension Orb where Glyph == Text {
    init(_ symbol: String, label: String, size: CGFloat = 40, fill: Color = Theme.chrome, tint: Color = Theme.primary,
         action: @escaping () -> Void) {
        // Set as text: an image that takes the place of another one comes out white in the
        // pictures `--render` draws. On the screen both look the same.
        self.init(label: label, size: size, fill: fill, tint: tint, action: action) { Text(Image(systemName: symbol)) }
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
            Capsule(style: .circular).frame(width: 17, height: 2)
            Capsule(style: .circular).frame(width: 11, height: 2)
        }
    }
}

/// Selection state of a row: empty ring, filled tick, or a lock for what must not be ended.
public struct Tick: View {
    private let isOn: Bool
    private let isPartly: Bool
    private let isLocked: Bool

    /// - Parameter isPartly: It stands for several things, and only some of them are ticked.
    public init(isOn: Bool, isPartly: Bool = false, isLocked: Bool = false) {
        self.isOn = isOn
        self.isPartly = isPartly
        self.isLocked = isLocked
    }

    public var body: some View {
        ZStack {
            if isLocked {
                Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
            } else {
                Circle().strokeBorder(Theme.tertiary.opacity(0.55), lineWidth: 1.5).opacity(isOn ? 0 : 1)
                Circle().fill(Theme.signal).opacity(isOn ? 1 : 0)
                Image(systemName: isPartly ? "minus" : "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.onSignal)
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
            .overlay(Capsule(style: .circular).strokeBorder(Theme.tertiary.opacity(0.4), lineWidth: 1))
    }
}

/// A small text button for the trailing edge of a row.
public struct PillButton: View {
    private let title: String
    private let symbol: String?
    private let isMain: Bool
    private let isWide: Bool
    private let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    /// - Parameters:
    ///   - symbol: A sign in front of the word, where the word alone would not say enough.
    ///   - isMain: The one thing a page is there for: inverted against the canvas, like the button
    ///     in the composer that does the same.
    ///   - isWide: Takes all the width there is, and is a little taller.
    public init(_ title: String, symbol: String? = nil, isMain: Bool = false, isWide: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isMain = isMain
        self.isWide = isWide
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(isMain ? Theme.onInverse : Theme.secondary) }
                Text(title)
            }
                .font(.system(size: isWide ? 13 : 12, weight: isMain ? .semibold : .medium))
                .foregroundStyle(isMain ? Theme.onInverse : Theme.primary)
                // A button says what it does in full; where room is short, the text beside it gives way.
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(maxWidth: isWide ? .infinity : nil)
                .frame(height: isWide ? 34 : 28)
                .background(isMain ? Theme.inverse : Theme.control, in: Capsule(style: .circular))
                .overlay(Capsule(style: .circular).strokeBorder(Theme.rim, lineWidth: 1))
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(Pressable())
        .keyTarget(activate: action)
    }
}

/// A choice between a few words, all of them visible at once.
public struct Choice<Value: Hashable>: View {
    private let options: [(value: Value, title: String)]
    private let selection: Value
    private let onSelect: (Value) -> Void

    public init(_ options: [(Value, String)], selection: Value, onSelect: @escaping (Value) -> Void) {
        self.options = options.map { (value: $0.0, title: $0.1) }
        self.selection = selection
        self.onSelect = onSelect
    }

    /// The thumb slides from one word to the next instead of jumping.
    @Namespace private var thumb

    public var body: some View {
        HStack(spacing: 1) {
            ForEach(options, id: \.value) { option in
                let isOn = option.value == selection
                Button { onSelect(option.value) } label: {
                    Text(option.title)
                        .font(.system(size: 11.5, weight: isOn ? .semibold : .medium))
                        .foregroundStyle(isOn ? Theme.primary : Theme.tertiary)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background {
                            if isOn {
                                // Raised like a key, so the choice reads at a glance on either canvas.
                                Capsule(style: .circular).fill(Theme.thumb)
                                    .overlay(Capsule(style: .circular).strokeBorder(Theme.rim, lineWidth: 1))
                                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Capsule(style: .circular))
                }
                .buttonStyle(.plain)
                .keyTarget(activate: { onSelect(option.value) })
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.control, in: Capsule(style: .circular))
        .animation(.easeOut(duration: 0.16), value: selection)
        .fixedSize()
    }
}

/// The look of an on/off switch. Used with `Toggle`, which keeps its accessibility behaviour.
public struct SwitchStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { SwitchGlyph(isOn: configuration.isOn).contentShape(Capsule(style: .circular)) }
        .buttonStyle(.plain)
        .keyTarget(activate: { configuration.isOn.toggle() })
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "on" : "off")
    }
}

/// The look of a switch, for a control that is larger than the switch alone.
struct SwitchGlyph: View {
    let isOn: Bool

    var body: some View {
        Capsule(style: .circular)
            .fill(isOn ? Theme.signal : Theme.control)
            .frame(width: 34, height: 20)
            .overlay(Capsule(style: .circular).strokeBorder(Theme.rim, lineWidth: 1))
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(.white).frame(width: 16, height: 16).padding(2).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
            }
            .animation(.easeOut(duration: 0.14), value: isOn)
    }
}

/// The keys of a shortcut as a button of their own: a click waits for new keys, the cross takes
/// them away.
public struct KeyRecorder: View {
    private let keys: String?
    private let isWaiting: Bool
    private let onRecord: () -> Void
    private let onClear: () -> Void

    /// - Parameters:
    ///   - keys: The keys as they are written, e.g. "⇧⌘A"; nil if there are none.
    ///   - isWaiting: The next key combination that is pressed becomes the shortcut.
    public init(keys: String?, isWaiting: Bool, onRecord: @escaping () -> Void, onClear: @escaping () -> Void) {
        self.keys = keys
        self.isWaiting = isWaiting
        self.onRecord = onRecord
        self.onClear = onClear
    }

    public var body: some View {
        let hasCross = keys != nil && !isWaiting
        HStack(spacing: 0) {
            Button(action: onRecord) {
                Text(isWaiting ? "Press keys" : keys ?? "Set keys")
                    .font(.system(size: 12, weight: keys == nil || isWaiting ? .medium : .semibold))
                    .foregroundStyle(isWaiting ? Theme.accent : keys == nil ? Theme.secondary : Theme.primary)
                    .fixedSize()
                    .padding(.leading, 12)
                    .padding(.trailing, hasCross ? 5 : 12)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyTarget(activate: onRecord)
            .help(keys == nil ? "Give it keys" : "Give it other keys")
            .accessibilityLabel(keys.map { "Keys: \($0). Change" } ?? "Set keys")
            if hasCross {
                Button(action: onClear) {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Theme.tertiary)
                        .frame(width: 24, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Take the keys away")
                .accessibilityLabel("Take the keys away")
            }
        }
        .background(Theme.control, in: Capsule(style: .circular))
        .overlay(Capsule(style: .circular).strokeBorder(isWaiting ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.rim), lineWidth: 1))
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

/// The bare slider: a track, how much of it is filled, and a knob.
public struct Track: View {
    @Binding private var value: Double
    private let zero: Double
    private let reached: Double?
    private let onEnd: () -> Void
    @GestureState private var isHeld = false

    /// - Parameters:
    ///   - value: Position between 0 and 1.
    ///   - zero: Where the track is filled from. Marked, if it is not the left end.
    ///   - reached: How far what it sets has come, if that takes a while: the track is filled up to
    ///     there, and catches up with the knob.
    ///   - onEnd: Called when the knob is let go.
    public init(value: Binding<Double>, zero: Double = 0, reached: Double? = nil, onEnd: @escaping () -> Void = {}) {
        _value = value
        self.zero = zero
        self.reached = reached
        self.onEnd = onEnd
    }

    public var body: some View {
        GeometryReader { box in
            let travel = max(box.size.width - 16, 1), filled = reached ?? value, from = min(filled, zero), to = max(filled, zero)
            ZStack(alignment: .leading) {
                Capsule(style: .circular).fill(Theme.highlight).frame(height: 6)
                Capsule(style: .circular).fill(Theme.signal)
                    .frame(width: travel * (to - from) + (zero == 0 ? 8 : 0), height: 6)
                    .offset(x: zero == 0 ? 0 : 8 + travel * from)
                if zero > 0 { Capsule(style: .circular).fill(Theme.tertiary).frame(width: 2, height: 12).offset(x: 7 + travel * zero) }
                Circle().fill(.white).frame(width: 16, height: 16).shadow(color: .black.opacity(0.25), radius: 2, y: 1).offset(x: travel * value)
            }
            .frame(height: 16)
            .animation(reached == nil || isHeld ? nil : .easeOut(duration: 0.6), value: [value, reached ?? 0])
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($isHeld) { _, isHeld, _ in isHeld = true }
                .onChanged { value = min(max(($0.location.x - 8) / travel, 0), 1) }
                .onEnded { _ in onEnd() })
        }
        .frame(height: 16)
    }
}

/// A slider in the app's own look: what it sets and where it stands, above a track with a knob.
public struct Fader: View {
    private let symbol: String
    private let title: String
    private let text: String
    @Binding private var value: Double
    private let reached: Double?
    private let onEnd: () -> Void

    /// - Parameters:
    ///   - text: The value as the user reads it, e.g. "70" or "Off".
    ///   - value: Position between 0 and 1.
    ///   - reached: How far what it sets has come, if that takes a while.
    ///   - onEnd: Called when the knob is let go.
    public init(symbol: String, title: String, text: String, value: Binding<Double>, reached: Double? = nil, onEnd: @escaping () -> Void = {}) {
        self.symbol = symbol
        self.title = title
        self.text = text
        _value = value
        self.reached = reached
        self.onEnd = onEnd
    }

    public var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.tertiary).frame(width: 16)
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary)
                Spacer()
                Text(text).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(Theme.primary)
            }
            Track(value: $value, reached: reached, onEnd: onEnd)
        }
        // With the keys on it, left and right move it by a sixteenth, as the Mac's own keys do.
        .keyTarget(.rounded(12), activate: {}, adjust: { step in
            value = min(max(value + Double(step) / 16, 0), 1)
            onEnd()
        })
        .accessibilityRepresentation {
            Slider(value: $value) { Text(title) } onEditingChanged: { isEditing in
                if !isEditing { onEnd() }
            }
        }
    }
}
