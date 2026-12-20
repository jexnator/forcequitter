import DesignKit
import SwiftUI

/// The whole panel: header, list, search capsule and tabs, laid out like a phone screen.
struct PanelView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.panelCorner, style: .continuous)
        VStack(spacing: 0) {
            Header(model: model)
            Group {
                if model.tab == .blocked { BlockedList(model: model) } else { ProgramList(model: model) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Rows dissolve into the canvas instead of being cut off by the header and the capsule.
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.03),
                                         .init(color: .black, location: 0.96), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            Composer(model: model)
            TabBar(model: model)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // One typeface family throughout: every system font below picks up the rounded design.
        .fontDesign(.rounded)
        .background(Theme.canvas)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// Menu and root buttons, the mark, and the line that talks to the user.
private struct Header: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressed = false

    var body: some View {
        let headline = model.headline
        VStack(spacing: 10) {
            ZStack {
                HStack {
                    Orb(label: "Menu", action: { AppMenu.pop(for: model) }) { MenuGlyph() }
                    Spacer()
                    Orb(root.symbol, label: root.label, tint: model.root == .on ? Theme.accent : Theme.primary,
                        action: model.rootPressed)
                }
                Mark()
                    .frame(width: 34, height: 34)
                    // Every finished action presses the kill switch once.
                    .scaleEffect(isPressed ? 0.78 : 1)
                    .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.5), value: isPressed)
                    .onChange(of: model.pulse) {
                        isPressed = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { isPressed = false }
                    }
                    .accessibilityHidden(true)
            }
            VStack(spacing: 4) {
                Text(headline.title)
                    .font(Theme.display(22))
                    .tracking(-0.2)
                    .foregroundStyle(headline.isWarning ? Theme.accent : Theme.secondary)
                    .lineLimit(1)
                    // Long program names shrink first and lose their middle last.
                    .minimumScaleFactor(0.62)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    if let detail = headline.detail {
                        Text(detail).foregroundStyle(Theme.tertiary).lineLimit(2).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let url = headline.reopen {
                        Button("Reopen") { model.reopen(url) }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                    }
                }
                .font(.system(size: 12))
            }
            // Fixed height with room for two lines of detail: the list below never jumps when the message changes.
            .frame(height: 64, alignment: .top)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: headline)
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
    }

    private var root: (symbol: String, label: String) {
        switch model.root {
        case .on: ("lock.open.fill", "Root access is on")
        case .needsApproval: ("lock.badge.clock.fill", "Root access waits for approval")
        case .off: ("lock.fill", "Turn on root access")
        case .unavailable: ("lock.slash.fill", "Root access is not available in this build")
        }
    }
}
