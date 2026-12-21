import CaptureCore
import DesignKit
import SwiftUI

/// What can be done with a capture once it is on the canvas.
struct CanvasActions {
    var copy: @MainActor () -> Void
    var save: @MainActor () -> Void
    var pin: @MainActor () -> Void
    var read: @MainActor () -> Void
    var close: @MainActor () -> Void
}

/// The tools for a capture: what to draw, in which colour and how thick, the way back and forth,
/// and what to do with the result. One row, so that it fits right under what was captured. What
/// is needed only now and then, a colour of one's own and the look of text, comes out in a second
/// row when it is asked for and goes away again.
struct Toolbar: View {
    @Bindable var model: CanvasModel
    let actions: CanvasActions
    /// The second row comes out above the first: for tools that stand above the capture or inside it.
    var opensUpward = false

    /// The row that is always there.
    static let bar = CGSize(width: 882, height: 46)
    /// Height of the row that comes and goes, and how far it stands off.
    static let drawer: CGFloat = 40, gap: CGFloat = 6
    /// Room around the tools for their shadow, where they have a window of their own.
    static let margin: CGFloat = 16

    /// What the tools take with the second row out or in.
    static func size(hasDrawer: Bool) -> CGSize {
        CGSize(width: bar.width, height: bar.height + (hasDrawer ? gap + drawer : 0))
    }

    var body: some View {
        VStack(spacing: Self.gap) {
            if opensUpward, model.hasDrawer { drawer }
            bar
            if !opensUpward, model.hasDrawer { drawer }
        }
        .frame(width: Self.bar.width, height: Self.size(hasDrawer: model.hasDrawer).height)
    }

    // MARK: The row that is always there

    private var bar: some View {
        HStack(spacing: 3) {
            ForEach(CanvasModel.Tool.allCases, id: \.self) { tool in
                // While the capture is still being framed no tool is in hand, and none is lit.
                glyph(tool.symbol, "\(tool.title) (\(tool.key.uppercased()))", isOn: model.tool == tool && !model.isLoose) { model.tool = tool }
            }
            rule
            ForEach(Ink.presets, id: \.ink) { preset in well(preset.ink, preset.name) }
            ownWell
            rule
            thickness
            rule
            glyph("arrow.uturn.backward", "Undo (⌘Z)", isEnabled: model.sheet.canUndo) { model.undo() }
            glyph("arrow.uturn.forward", "Redo (⇧⌘Z)", isEnabled: model.sheet.canRedo) { model.redo() }
            rule
            glyph("text.viewfinder", "Copy the text in it", action: actions.read)
            glyph("pin", "Pin on screen", action: actions.pin)
            glyph("square.and.arrow.down", "Save (⌘S)", action: actions.save)
            copyButton
            glyph("xmark", "Close (Esc)", action: actions.close)
        }
        .padding(.horizontal, 8)
        .frame(width: Self.bar.width, height: Self.bar.height)
        .background(plate(corner: 15))
    }

    private func well(_ ink: Ink, _ name: String) -> some View {
        let isOn = model.style.ink == ink
        return Button { model.setInk(ink) } label: {
            Circle().fill(Color(cgColor: ink.color))
                .frame(width: 14, height: 14)
                // The lightest and the darkest need an edge to stand off from the plate.
                .overlay(Circle().strokeBorder(Theme.primary.opacity(ink == .white || ink == .black ? 0.35 : 0), lineWidth: 1))
                .padding(2.5)
                .overlay(Circle().strokeBorder(Theme.primary, lineWidth: isOn ? 1.5 : 0))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// The user's own colour: a ring of all colours around what was mixed, or around nothing yet.
    private var ownWell: some View {
        let shown = model.hovered ?? model.custom, isOn = model.custom.map { model.style.ink == $0 } ?? false
        return Button { model.toggleMixer() } label: {
            Circle().strokeBorder(AngularGradient(colors: Self.wheel, center: .center), lineWidth: 2.5)
                .background(Circle().fill(shown.map { Color(cgColor: $0.color) } ?? .clear).padding(3.5))
                .frame(width: 17, height: 17)
                .padding(2.5)
                .overlay(Circle().strokeBorder(Theme.primary, lineWidth: isOn || model.isMixing ? 1.5 : 0))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("A colour of your own")
        .accessibilityLabel("A colour of your own")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// How thick: a dot that grows with the slider says more than a number.
    @ViewBuilder private var thickness: some View {
        Circle().fill(Color(cgColor: model.style.ink.color))
            .frame(width: 3 + model.style.width, height: 3 + model.style.width)
            .frame(width: 16, height: 16)
        Slider(value: Binding(get: { model.style.width }, set: { model.setWidth($0) }), in: Style.widths) { isEditing in
            if !isEditing { model.settleStyle() }
        }
        .controlSize(.mini)
        .tint(Theme.signal)
        .frame(width: 66)
        .help("Thickness of lines, and size of text and badges")
        .accessibilityLabel("Thickness")
    }

    private var copyButton: some View {
        Button(action: actions.copy) {
            HStack(spacing: 5) {
                Image(systemName: "doc.on.doc").font(.system(size: 11, weight: .semibold))
                Text("Copy").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Theme.onSignal)
            .fixedSize()
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(Theme.signal, in: Capsule(style: .circular))
        }
        .buttonStyle(Pressable())
        .help("Copy (⌘C)")
    }

    // MARK: The row that comes and goes

    private var drawer: some View {
        HStack(spacing: 3) {
            if model.isMixing { mixer }
            if model.isMixing, model.showsLettering { rule }
            if model.showsLettering { lettering }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.drawer)
        .background(plate(corner: 13))
    }

    /// Any colour there is: its place on the wheel, how much of it, how light. Or straight out
    /// of the picture.
    @ViewBuilder private var mixer: some View {
        glyph("eyedropper", "Take a colour out of the picture (I)", isOn: model.isPicking) { model.isPicking.toggle() }
        let mix = model.mixer
        Strip(value: mix.hue, colors: Self.wheel, label: "Colour") { model.mix(hue: $0) } onEnd: { model.settleStyle() }
        Strip(value: mix.saturation, colors: [Ink(hue: mix.hue, saturation: 0, brightness: mix.brightness), Ink(hue: mix.hue, brightness: mix.brightness)].map(Self.color),
              label: "Amount of colour") { model.mix(saturation: $0) } onEnd: { model.settleStyle() }
        Strip(value: mix.brightness, colors: [.black, Self.color(Ink(hue: mix.hue, saturation: mix.saturation))],
              label: "Lightness") { model.mix(brightness: $0) } onEnd: { model.settleStyle() }
    }

    @ViewBuilder private var lettering: some View {
        ForEach(Face.allCases, id: \.self) { face in
            chip(face.title, face.title, font: Font(Lettering.font(Style(face: face, heft: .regular), size: 12.5)), isOn: model.style.face == face) {
                model.letter { $0.face = face }
            }
        }
        rule
        // One letter in each weight the typeface has; a weight it lacks cannot be chosen.
        ForEach(Heft.allCases, id: \.self) { heft in
            chip("A", heft.title, font: Font(Lettering.font(Style(face: model.style.face, heft: heft), size: 14)), isOn: model.style.heft == heft,
                 isEnabled: Lettering.offers(heft, in: model.style.face)) {
                model.letter { $0.heft = heft }
            }
        }
        rule
        glyph("italic", "Italic (⌘I)", isOn: model.style.isItalic) { model.letter { $0.isItalic.toggle() } }
        glyph("underline", "Underlined (⌘U)", isOn: model.style.isUnderlined) { model.letter { $0.isUnderlined.toggle() } }
        glyph("strikethrough", "Struck through (⇧⌘X)", isOn: model.style.isStruck) { model.letter { $0.isStruck.toggle() } }
    }

    // MARK: Parts

    /// All colours once around, for the ring and the first slider.
    private static let wheel = stride(from: 0.0, through: 1.0, by: 1.0 / 12).map { color(Ink(hue: $0)) }

    private static func color(_ ink: Ink) -> Color {
        Color(cgColor: ink.color)
    }

    private func plate(corner: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Theme.canvas)
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 9, y: 3)
    }

    private var rule: some View {
        Rectangle().fill(Theme.hairline).frame(width: 1, height: 22).padding(.horizontal, 3)
    }

    private func glyph(_ symbol: String, _ label: String, isOn: Bool = false, isEnabled: Bool = true, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isOn ? Theme.onSignal : Theme.primary.opacity(isEnabled ? 1 : 0.3))
                .frame(width: 29, height: 30)
                .background(isOn ? Theme.signal : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// A choice that is shown by a word or a letter set the way it will look.
    private func chip(_ text: String, _ label: String, font: Font, isOn: Bool, isEnabled: Bool = true, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(font)
                .foregroundStyle(isOn ? Theme.onSignal : Theme.primary.opacity(isEnabled ? 1 : 0.3))
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(minWidth: 29, minHeight: 28, maxHeight: 28)
                .background(isOn ? Theme.signal : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A slider on a band of the colours it chooses between.
private struct Strip: View {
    /// Between 0 and 1.
    let value: Double
    let colors: [Color]
    let label: String
    let onChange: (Double) -> Void
    let onEnd: () -> Void

    private static let knob: CGFloat = 14

    var body: some View {
        GeometryReader { geometry in
            let run = max(geometry.size.width - Self.knob, 1)
            ZStack(alignment: .leading) {
                Capsule(style: .circular).fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 10)
                    .overlay(Capsule(style: .circular).strokeBorder(Theme.primary.opacity(0.18), lineWidth: 1))
                    .padding(.horizontal, 2)
                Circle().fill(.white)
                    .overlay(Circle().strokeBorder(.black.opacity(0.22), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .frame(width: Self.knob, height: Self.knob)
                    .offset(x: run * value)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onChange(min(max(($0.location.x - Self.knob / 2) / run, 0), 1)) }
                .onEnded { _ in onEnd() })
        }
        .frame(width: 92, height: 26)
        .padding(.horizontal, 3)
        .help(label)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            onChange(min(max(value + (direction == .increment ? 0.05 : -0.05), 0), 1))
            onEnd()
        }
    }
}
