import DesignKit
import SwiftUI

/// The capsule at the bottom, modelled on Claude's composer: search on the left, the two verdicts on the right.
struct Composer: View {
    @ObservedObject var model: AppModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Orb("plus", label: "Block a program that is not running…", size: 36, fill: Theme.control, action: model.blockFromDisk)
            TextField("", text: $model.query, prompt: Text(model.tab == .blocked ? "Search blocked" : "Search").foregroundColor(Theme.tertiary))
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(Theme.primary)
                .focused($isFocused)
                .accessibilityLabel("Search")
            Group {
                Orb("nosign", label: "Block for good (⌘↩)", size: 36, fill: Theme.control) { model.terminate(.block) }
                Orb("xmark", label: "Force quit (↩)", size: 36, fill: Theme.inverse, tint: Theme.onInverse) { model.terminate(.quit) }
                    .overlay(alignment: .topTrailing) { count }
            }
            .disabled(!model.canAct)
        }
        .padding(.horizontal, 11)
        .frame(height: 58)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.rim, lineWidth: 1))
        .padding(.horizontal, 12)
        .onAppear { isFocused = true }
    }

    /// How many rows the buttons are about to hit.
    @ViewBuilder private var count: some View {
        if model.selection.count > 1 {
            Text("\(model.selection.count)")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.onSignal)
                .padding(.horizontal, 5)
                .frame(minWidth: 16, minHeight: 16)
                .background(Theme.signal, in: Capsule())
                .offset(x: 5, y: -5)
                .accessibilityHidden(true)
        }
    }
}

/// Four tabs; the active one spells out its name.
struct TabBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppModel.Tab.allCases) { tab in
                let isOn = model.tab == tab
                Button { model.tab = tab } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.symbol).font(.system(size: 15, weight: .medium))
                        if isOn { Text(tab.title).font(.system(size: 13, weight: .medium)).fixedSize() }
                    }
                    .foregroundStyle(isOn ? Theme.primary : Theme.tertiary)
                    .padding(.horizontal, 15)
                    .frame(height: 38)
                    .background(isOn ? Theme.highlight : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(Pressable())
                .help("\(tab.title) (⌘\(tab.rawValue + 1))")
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .animation(.easeOut(duration: 0.18), value: model.tab)
    }
}
