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
/// and what to do with the result. One row, so that it fits right under what was captured.
struct Toolbar: View {
    @Bindable var model: CanvasModel
    let actions: CanvasActions

    static let size = CGSize(width: 826, height: 46)

    var body: some View {
        HStack(spacing: 3) {
            ForEach(CanvasModel.Tool.allCases, id: \.self) { tool in
                glyph(tool.symbol, "\(tool.title) (\(tool.key.uppercased()))", isOn: model.tool == tool) { model.tool = tool }
            }
            rule
            ForEach(Ink.allCases, id: \.self) { ink in
                Button { model.setInk(ink) } label: {
                    Circle().fill(Color(cgColor: ink.color))
                        .frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(Theme.primary.opacity(ink == .white || ink == .black ? 0.35 : 0), lineWidth: 1))
                        .padding(2.5)
                        .overlay(Circle().strokeBorder(Theme.primary, lineWidth: model.style.ink == ink ? 1.5 : 0))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(ink.rawValue.capitalized)
                .accessibilityLabel(ink.rawValue.capitalized)
                .accessibilityAddTraits(model.style.ink == ink ? .isSelected : [])
            }
            rule
            // How thick: a dot that grows with the slider says more than a number.
            Circle().fill(Color(cgColor: model.style.ink.color)).frame(width: 3 + model.style.width, height: 3 + model.style.width).frame(width: 16, height: 16)
            Slider(value: Binding(get: { model.style.width }, set: { model.setWidth($0) }), in: Style.widths) { isEditing in
                if !isEditing { model.settleStyle() }
            }
            .controlSize(.mini)
            .tint(Theme.signal)
            .frame(width: 66)
            .help("Thickness of lines, and size of text and badges")
            .accessibilityLabel("Thickness")
            rule
            glyph("arrow.uturn.backward", "Undo (⌘Z)", isEnabled: model.sheet.canUndo) { model.undo() }
            glyph("arrow.uturn.forward", "Redo (⇧⌘Z)", isEnabled: model.sheet.canRedo) { model.redo() }
            rule
            glyph("text.viewfinder", "Copy the text in it", action: actions.read)
            glyph("pin", "Pin on screen", action: actions.pin)
            glyph("square.and.arrow.down", "Save (⌘S)", action: actions.save)
            Button(action: actions.copy) {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.doc").font(.system(size: 11, weight: .semibold))
                    Text("Copy").font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Theme.onSignal)
                .fixedSize()
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(Theme.signal, in: Capsule())
            }
            .buttonStyle(Pressable())
            .help("Copy (⌘C)")
            glyph("xmark", "Close (Esc)", action: actions.close)
        }
        .padding(.horizontal, 8)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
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
}
