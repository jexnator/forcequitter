import DesignKit
import ModuleKit
import SwiftUI

/// The whole panel. Which module is on screen is chosen in a rail down the left edge; the areas
/// within it are chosen along the bottom, where the hand already is after typing.
struct PanelView: View {
    let shell: ShellModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.panelCorner, style: .continuous)
        let module = shell.overlay == nil ? shell.registry.current : nil
        HStack(spacing: 0) {
            // A rail with a single entry would say nothing.
            if shell.registry.dock.count > 1 { Rail(shell: shell) }
            VStack(spacing: 0) {
                Header(shell: shell)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Rows dissolve into the canvas instead of being cut off by the header and the capsule.
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.03),
                                                 .init(color: .black, location: 0.96), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                Composer(shell: shell)
                if let module, module.scopes.count > 1 {
                    ScopeBar(module: module)
                } else {
                    Color.clear.frame(height: 12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // One typeface family throughout: every system font below picks up the rounded design.
        .fontDesign(.rounded)
        .background(Theme.canvas)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
    }

    @ViewBuilder private var content: some View {
        switch shell.overlay {
        case .modules: ModulesSheet(shell: shell)
        case .palette: PaletteList(shell: shell)
        case nil: shell.registry.current?.view().id(shell.registry.active)
        }
    }
}

/// Menu and root buttons, the mark, and the line that talks to the user.
private struct Header: View {
    let shell: ShellModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressed = false

    var body: some View {
        let headline = shell.headline
        // What Forcequitter is doing to the system right now takes the place of the small print,
        // unless there is news to read.
        let states = shell.overlay == nil && shell.notice == nil && !headline.isAlert ? shell.registry.states : []
        VStack(spacing: 10) {
            ZStack {
                HStack {
                    Orb(label: shell.overlay == .modules ? "Back" : "Modules and settings (⌘,)", action: shell.toggleModules) {
                        if shell.overlay == .modules && shell.registry.current != nil { Image(systemName: "xmark") } else { MenuGlyph() }
                    }
                    Spacer()
                    Orb(root.symbol, label: root.label, tint: shell.host.root == .on ? Theme.accent : Theme.primary, action: shell.switchRoot)
                }
                Mark()
                    .frame(width: 34, height: 34)
                    // Every finished action presses the kill switch once.
                    .scaleEffect(isPressed ? 0.78 : 1)
                    .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.5), value: isPressed)
                    .onChange(of: shell.host.beat) {
                        isPressed = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { isPressed = false }
                    }
                    .accessibilityHidden(true)
            }
            VStack(spacing: 4) {
                Text(headline.title)
                    .font(Theme.display(22))
                    .tracking(-0.2)
                    .foregroundStyle(headline.isAlert ? Theme.accent : Theme.secondary)
                    .lineLimit(1)
                    // Long program names shrink first and lose their middle last.
                    .minimumScaleFactor(0.62)
                    .truncationMode(.middle)
                if states.isEmpty {
                    HStack(spacing: 6) {
                        if let detail = headline.detail {
                            Text(detail).foregroundStyle(Theme.tertiary).lineLimit(2).multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let offer = headline.offer {
                            Button(offer.title, action: offer.run).buttonStyle(.plain).foregroundStyle(Theme.accent)
                        }
                    }
                    .font(.system(size: 12))
                } else {
                    StateChips(states: states).padding(.top, 2)
                }
            }
            // Fixed height with room for two lines of detail: the list below never jumps when the message changes.
            .frame(height: 64, alignment: .top)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: headline)
            .accessibilityElement(children: .contain)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
    }

    private var root: (symbol: String, label: String) {
        switch shell.host.root {
        case .on: ("lock.open.fill", "Root access is on. Click to turn it off")
        case .needsApproval: ("lock.badge.clock.fill", "Root access waits for your approval in System Settings")
        case .off: ("lock.fill", "Root access is off. Click to turn it on")
        case .unavailable: ("lock.slash.fill", "Root access is not available in this build")
        }
    }
}

/// One chip for everything Forcequitter is changing on the system right now. Its cross ends it.
private struct StateChips: View {
    let states: [ActiveState]

    var body: some View {
        // As many as fit; the rest is counted, and all of them are listed under Modules and settings.
        ViewThatFits(in: .horizontal) {
            ForEach((1...states.count).reversed(), id: \.self) { shown in
                HStack(spacing: 6) {
                    ForEach(states.prefix(shown)) { state in chip(state) }
                    if shown < states.count {
                        Text("+\(states.count - shown)").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.tertiary)
                    }
                }
                .fixedSize()
            }
        }
    }

    private func chip(_ state: ActiveState) -> some View {
        Button(action: state.end) {
            HStack(spacing: 5) {
                Image(systemName: state.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                Text(state.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.secondary)
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Theme.highlight, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.rim, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(Pressable())
        .help("End “\(state.title)”")
        .accessibilityLabel("End \(state.title)")
    }
}

/// The areas of the module on screen, along the bottom. The active one is lit.
private struct ScopeBar: View {
    let module: any ForcequitterModule

    var body: some View {
        HStack(spacing: 2) {
            ForEach(module.scopes) { scope in
                let isOn = module.scope == scope.id
                Button { module.scope = scope.id } label: {
                    Text(scope.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isOn ? Theme.primary : Theme.tertiary)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .background(isOn ? Theme.highlight : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(Pressable())
                .help("\(scope.title) (⌃⇥ moves on)")
                .accessibilityLabel(scope.title)
                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .animation(.easeOut(duration: 0.18), value: module.scope)
    }
}

/// One entry per switched-on module, down the left edge. The module on screen is lit and marked
/// in the signal colour; a dot says that a module is changing something on the Mac right now.
private struct Rail: View {
    let shell: ShellModel

    static let width: CGFloat = 62

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 3) {
                ForEach(Array(shell.registry.dock.enumerated()), id: \.element.id) { index, manifest in
                    let isOn = shell.registry.active == manifest.id && shell.overlay != .modules
                    Button { shell.open(manifest.id) } label: {
                        // A symbol alone would have to be learnt; with its name it only has to be read.
                        VStack(spacing: 3) {
                            Image(systemName: manifest.symbol).font(.system(size: 15, weight: .medium)).frame(height: 18)
                            Text(manifest.title).font(.system(size: 9, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(isOn ? Theme.primary : Theme.tertiary)
                        .frame(width: 52, height: 44)
                        .background(isOn ? Theme.highlight : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            if shell.registry.isBusy(manifest.id) { Circle().fill(Theme.accent).frame(width: 6, height: 6).padding(5) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(Pressable())
                    .frame(width: Self.width)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Theme.signal).frame(width: 3, height: isOn ? 20 : 0).opacity(isOn ? 1 : 0)
                    }
                    .help(index < 9 ? "\(manifest.title) (⌘\(index + 1))" : manifest.title)
                    .accessibilityLabel(manifest.title)
                    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.vertical, 14)
            .animation(.easeOut(duration: 0.18), value: shell.registry.active)
        }
        .frame(width: Self.width)
        .background(Theme.surface.opacity(0.6))
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.hairline).frame(width: 1) }
    }
}
