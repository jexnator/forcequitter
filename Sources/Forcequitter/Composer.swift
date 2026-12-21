import DesignKit
import ModuleKit
import SwiftUI

/// The capsule at the bottom, modelled on Claude's composer. It searches the module on screen and
/// carries that module's buttons; with ⌘K it turns into the command palette for all of them.
struct Composer: View {
    @Bindable var shell: ShellModel
    @FocusState private var isFocused: Bool

    var body: some View {
        let actions = shell.overlay == nil ? shell.registry.current?.actions ?? [] : []
        let leading = actions.filter { $0.role == .leading }
        HStack(spacing: 8) {
            ForEach(leading) { button($0) }
            TextField("", text: $shell.text, prompt: Text(shell.prompt).foregroundColor(Theme.tertiary))
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(Theme.primary)
                .focused($isFocused)
                .overlay(alignment: .leading) {
                    // What Tab would complete, in the place where it would appear.
                    if let completion = shell.completion {
                        (Text(shell.text).foregroundColor(.clear) + Text(completion).foregroundColor(Theme.tertiary))
                            .font(.system(size: 15))
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, leading.isEmpty ? 9 : 0)
                .accessibilityLabel(shell.prompt)
            if shell.overlay == .palette {
                Orb("return", label: "Run (↩)", size: 36, fill: Theme.inverse, tint: Theme.onInverse) {
                    let commands = shell.commands
                    if commands.indices.contains(shell.highlighted) { shell.run(commands[shell.highlighted]) }
                }
                .disabled(shell.commands.isEmpty)
            } else if shell.text.isEmpty {
                Button(action: shell.togglePalette) { KeyCap("⌘K") }
                    .buttonStyle(Pressable())
                    .help("Commands of all modules (⌘K)")
                    .accessibilityLabel("Command palette")
            }
            ForEach(actions.filter { $0.role != .leading }) { button($0) }
        }
        .padding(.horizontal, 11)
        .frame(height: 58)
        .background(Theme.surface, in: Capsule(style: .circular))
        .overlay(Capsule(style: .circular).strokeBorder(Theme.rim, lineWidth: 1))
        .padding(.horizontal, 12)
        .onAppear { isFocused = true }
        // Whatever comes up over the module, what is typed next goes here.
        .onChange(of: shell.overlay) { isFocused = true }
    }

    private func button(_ action: Action) -> some View {
        let isPrimary = action.role == .primary
        let hint = switch action.role {
        case .primary: " (↩)"
        case .secondary: " (⌘↩)"
        case .leading: ""
        }
        return Orb(action.symbol, label: action.label + hint, size: 36, fill: isPrimary ? Theme.inverse : Theme.control,
                   tint: isPrimary ? Theme.onInverse : Theme.primary, action: action.run)
            .overlay(alignment: .topTrailing) {
                // How many rows the button is about to hit.
                if action.count > 1 {
                    Text("\(action.count)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.onSignal)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Theme.signal, in: Capsule(style: .circular))
                        .offset(x: 5, y: -5)
                        .accessibilityHidden(true)
                }
            }
            .disabled(!action.isEnabled)
    }
}
