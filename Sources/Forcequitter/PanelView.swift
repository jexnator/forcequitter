import DesignKit
import ModuleKit
import SwiftUI

/// The whole panel. Which module is on screen is chosen in a rail down the left edge; the areas
/// within it are chosen along the bottom, where the hand already is after typing.
///
/// Rail and bottom bar are one frame in the shape of an L, a shade behind the canvas. The canvas
/// lies in its corner as the page, and whatever is chosen, a module or an area, is a tab of the
/// page's own colour that grows out of it. So the two ways of moving read as one thing, and what
/// is on the page is visibly the page of the tab it hangs on.
struct PanelView: View {
    let shell: ShellModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.panelCorner, style: .continuous)
        let module = shell.overlay == nil ? shell.registry.current : nil
        // A rail with a single entry would say nothing.
        let hasRail = shell.registry.dock.count > 1
        let hasAreas = (module?.scopes.count ?? 0) > 1
        HStack(spacing: 0) {
            if hasRail { Rail(shell: shell) }
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    Header(shell: shell)
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // Rows dissolve into the canvas instead of being cut off by the header and the capsule.
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.03),
                                                     .init(color: .black, location: 0.96), .init(color: .clear, location: 1)],
                                             startPoint: .top, endPoint: .bottom))
                    Composer(shell: shell).padding(.bottom, 12)
                }
                .background(Theme.canvas)
                // The page: round where it meets the frame, square where it meets the panel's edge.
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: hasRail ? 18 : 0, bottomLeadingRadius: hasRail && hasAreas ? 18 : 0,
                                                  bottomTrailingRadius: hasAreas ? 18 : 0, style: .continuous))
                if let module, hasAreas { AreaBar(module: module) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // One typeface family throughout: every system font below picks up the rounded design.
        .fontDesign(.rounded)
        // Every button, switch and slider below can be reached with the arrow keys and Tab.
        .environment(shell.keys)
        .background(hasRail || hasAreas ? Theme.frame : Theme.canvas)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
        .still(reduceMotion)
    }

    @ViewBuilder private var content: some View {
        switch shell.overlay {
        case .modules: ModulesSheet(shell: shell)
        case .shortcuts: ShortcutsSheet(shell: shell)
        case .palette: PaletteList(shell: shell)
        case nil: shell.registry.current?.view().id(shell.registry.active)
        }
    }
}

/// Menu and root buttons, the mark, and the line that talks to the user.
private struct Header: View {
    let shell: ShellModel
    @State private var isPressed = false

    var body: some View {
        let headline = shell.headline, states = shell.overlay == nil ? shell.registry.ongoing : []
        VStack(spacing: 6) {
            ZStack {
                HStack {
                    // One button for the way in and the way back, so that it stays the same control
                    // whatever lies over the module.
                    Orb(label: shell.overlay == .modules || shell.overlay == .shortcuts ? "Back" : "Modules and settings (⌘,)") {
                        if shell.overlay == .shortcuts { shell.closeShortcuts() } else { shell.toggleModules() }
                    } glyph: {
                        if shell.overlay == .shortcuts {
                            Image(systemName: "chevron.left")
                        } else if shell.overlay == .modules && shell.registry.current != nil {
                            Image(systemName: "xmark")
                        } else {
                            MenuGlyph()
                        }
                    }
                    Spacer()
                    Orb(root.symbol, label: root.label, tint: shell.host.root == .on ? Theme.accent : Theme.primary, action: shell.switchRoot)
                }
                Mark()
                    .frame(width: 34, height: 34)
                    // Every finished action presses the kill switch once.
                    .scaleEffect(isPressed ? 0.78 : 1)
                    .animation(.spring(response: 0.3, dampingFraction: 0.5), value: isPressed)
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
                // Below the small print, what Forcequitter is doing to the system right now. Only
                // a message that needs the room for a second line of its own goes before it.
                ViewThatFits(in: .vertical) {
                    if !states.isEmpty {
                        VStack(spacing: 5) {
                            if headline.detail != nil { small(headline, lines: 1) }
                            StateChips(states: states)
                        }
                    }
                    small(headline, lines: 2)
                }
                .font(.system(size: 12))
            }
            // Fixed height with room for all of it: the list below never jumps when the message
            // changes, or when something starts or ends.
            .frame(height: 72, alignment: .top)
            .frame(maxWidth: .infinity)
            .animation(.easeOut(duration: 0.2), value: headline)
            .accessibilityElement(children: .contain)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
    }

    /// The small print, and what can be done about it: behind it if both fit on a line, else on
    /// a line of its own.
    @ViewBuilder private func small(_ headline: Headline, lines: Int) -> some View {
        let detail = headline.detail.map { Text($0.holdingUnits).foregroundStyle(Theme.tertiary) }
        if let offer = headline.offer {
            let button = Button(offer.title, action: offer.run).buttonStyle(.plain).foregroundStyle(Theme.accent).fixedSize()
                .keyTarget(isAside: true, activate: offer.run)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { detail.fixedSize(); button }
                VStack(spacing: 3) { detail.lineLimit(1).minimumScaleFactor(0.85); button }
            }
        } else {
            // Rather a little smaller than cut off.
            detail.lineLimit(lines).minimumScaleFactor(lines == 1 ? 0.8 : 1).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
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
                // Set as text, for the pictures `--render` draws: see `Orb`.
                Text(Image(systemName: state.symbol)).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                Text(state.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.secondary)
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Theme.highlight, in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(Theme.rim, lineWidth: 1))
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(Pressable())
        .keyTarget(isAside: true, activate: state.end)
        .help("End “\(state.title)”")
        .accessibilityLabel("End \(state.title)")
    }
}

/// The areas of the module on screen, along the bottom of the frame. The one on screen is a tab
/// of the page's colour that hangs from the page.
private struct AreaBar: View {
    let module: any ForcequitterModule

    static let height: CGFloat = 44

    var body: some View {
        // Five areas stand closer together than two: every title stays whole and on one line.
        let isTight = module.scopes.count > 4
        HStack(spacing: isTight ? 2 : 10) {
            ForEach(module.scopes) { scope in
                let isOn = module.scope == scope.id
                Button { module.scope = scope.id } label: {
                    Text(scope.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isOn ? Theme.primary : Theme.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, isTight ? 10 : 16)
                        .frame(height: 34)
                        .background(isOn ? Theme.canvas : .clear, in: Tab(grows: .top))
                        .contentShape(Rectangle())
                }
                .buttonStyle(Pressable())
                .help("\(scope.title) (⌃⇥ moves on)")
                .accessibilityLabel(scope.title)
                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: Self.height, alignment: .top)
        .animation(.easeOut(duration: 0.18), value: module.scope)
    }
}

/// One entry per switched-on module, down the left side of the frame. The module on screen is a
/// tab of the page's colour that grows out of the page, marked in the signal colour; a dot says
/// that a module is changing something on the Mac right now.
struct Rail: View {
    let shell: ShellModel

    static let width: CGFloat = 68
    private static let spacing: CGFloat = 3
    private static let padding: (top: CGFloat, bottom: CGFloat) = (22, 14)

    /// How tall an entry is: as tall as it likes to be while all of them fit, a little less
    /// when there are many, and never so little that its name gets cramped. Beyond that the
    /// rail scrolls.
    static func height(for count: Int, in room: CGFloat = Theme.panelSize.height) -> CGFloat {
        guard count > 0 else { return 46 }
        let each = (room - padding.top - padding.bottom - spacing * CGFloat(count - 1)) / CGFloat(count)
        return max(38, min(46, each.rounded(.down)))
    }

    var body: some View {
        let height = Self.height(for: shell.registry.dock.count)
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: Self.spacing) {
                ForEach(Array(shell.registry.dock.enumerated()), id: \.element.id) { index, manifest in
                    let isOn = shell.registry.active == manifest.id && shell.overlay != .modules && shell.overlay != .shortcuts
                    Button { shell.open(manifest.id) } label: {
                        // A symbol alone would have to be learnt; with its name it only has to be read.
                        VStack(spacing: 3) {
                            Image(systemName: manifest.symbol).font(.system(size: 15, weight: .medium)).frame(height: 18)
                            Text(manifest.title).font(.system(size: 9, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(isOn ? Theme.primary : Theme.tertiary)
                        .padding(.leading, 7)
                        .padding(.trailing, 3)
                        .frame(width: Self.width - 5, height: height)
                        .background(isOn ? Theme.canvas : .clear, in: Tab(grows: .trailing))
                        .overlay(alignment: .leading) {
                            Capsule(style: .circular).fill(Theme.signal).frame(width: 3, height: 18).padding(.leading, 3).opacity(isOn ? 1 : 0)
                        }
                        .overlay(alignment: .topTrailing) {
                            if shell.registry.isBusy(manifest.id) { Circle().fill(Theme.accent).frame(width: 6, height: 6).padding(.top, 6).padding(.trailing, 10) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(Pressable())
                    // Flush with the page, so that the tab and the page are one shape.
                    .frame(width: Self.width, alignment: .trailing)
                    .help(index < 9 ? "\(manifest.title) (⌘\(index + 1))" : manifest.title)
                    .accessibilityLabel(manifest.title)
                    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.top, Self.padding.top)
            .padding(.bottom, Self.padding.bottom)
            .animation(.easeOut(duration: 0.18), value: shell.registry.active)
        }
        .frame(width: Self.width)
    }
}

/// The shape of what is chosen in the frame: a tab that grows out of the page. Its far corners are
/// round; where it meets the page it flares out in two small curves, so that tab and page are one
/// outline without a notch.
private struct Tab: Shape {
    enum Side {
        /// The page lies to the right: a tab in the rail.
        case trailing
        /// The page lies above: a tab in the bar along the bottom.
        case top
    }

    let grows: Side
    private let corner: CGFloat = 13
    private let flare: CGFloat = 7

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch grows {
        case .trailing:
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY - flare))
            path.addQuadCurve(to: CGPoint(x: rect.maxX - flare, y: rect.minY), control: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + corner, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY + corner), control: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - corner))
            path.addQuadCurve(to: CGPoint(x: rect.minX + corner, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX - flare, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY + flare), control: CGPoint(x: rect.maxX, y: rect.maxY))
        case .top:
            path.move(to: CGPoint(x: rect.minX - flare, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY + flare), control: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - corner))
            path.addQuadCurve(to: CGPoint(x: rect.minX + corner, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX - corner, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - corner), control: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + flare))
            path.addQuadCurve(to: CGPoint(x: rect.maxX + flare, y: rect.minY), control: CGPoint(x: rect.maxX, y: rect.minY))
        }
        path.closeSubpath()
        return path
    }
}
