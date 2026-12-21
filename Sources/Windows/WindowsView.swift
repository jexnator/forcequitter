import DesignKit
import SwiftUI
import WindowsCore

struct WindowsView: View {
    let model: WindowsModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                switch model.area {
                case .profiles: profiles
                case .arrange: arrange
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    // MARK: Profiles

    @ViewBuilder private var profiles: some View {
        if model.profiles.isEmpty {
            EmptyState("Arrange your windows the way you work.\nThen type a name below and press Return.").padding(.vertical, 30)
        }
        ForEach(model.profiles) { profile in
            ProfileRow(model: model, profile: profile)
        }
    }

    // MARK: Single windows

    @ViewBuilder private var arrange: some View {
        Card {
            VStack(spacing: 12) {
                DeskMap(desks: model.setup.desks.map(\.frame), pieces: model.windows.reversed().filter { !$0.isMinimized }.map { window in
                    DeskMap.Piece(id: window.ticket, frame: window.frame, icon: window.appPath, isLit: window.ticket == model.target?.ticket)
                }) { model.pick($0) }
                    .frame(maxHeight: 150)
                    .accessibilityHidden(true)
                TilePicker(model: model)
            }
        }
        ListRow(title: "Keys for every place", detail: "⌃⌥ and an arrow for the halves") {
            SymbolIcon("keyboard")
        } trailing: {
            PillButton("Shortcuts") { model.showShortcuts() }
        }
        if !model.windows.isEmpty { SectionTitle("Within reach").frame(maxWidth: .infinity, alignment: .leading) }
        ForEach(model.windows) { window in
            Button { model.pick(window.ticket) } label: {
                ListRow(title: window.appName, detail: window.title.isEmpty ? "No title" : window.title, isLit: window.ticket == model.selected) {
                    FileIcon(window.appPath)
                } trailing: {
                    Text(window.isMinimized ? "minimized" : model.setup.desks.count > 1 ? model.setup.desk(for: window.frame)?.name ?? "" : "")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(window.ticket == model.selected ? .isSelected : [])
        }
    }
}

/// A profile: a small picture of where its windows go on the desk at hand, and what to do with it.
private struct ProfileRow: View {
    let model: WindowsModel
    let profile: Profile

    @State private var isHovered = false

    /// What can be done with the profile, unfolded under it as a menu.
    private var choices: [Option] {
        var choices = [Option("Save again", symbol: "arrow.triangle.2.circlepath", note: model.reachesEveryDesktop ? "Every desktop" : "This desktop",
                              help: "Takes the windows as they are now as its picture for this desk") { model.keep(as: profile.name) }]
        // Only where macOS hands out one desktop at a time is a profile built up desktop by desktop.
        if !model.reachesEveryDesktop {
            choices.append(Option("Add this desktop", symbol: "plus.rectangle.on.rectangle", help: "Adds the windows of the desktop in front to what it already holds") {
                model.add(to: profile)
            })
        }
        choices.append(Option("Rename", symbol: "pencil") { model.startRenaming(profile) })
        choices.append(Option("Delete", symbol: "trash", isGrave: true) { model.remove(profile) })
        return choices
    }

    var body: some View {
        let picture = model.picture(of: profile), isPicked = model.picked == profile.id, isBusy = model.arranging == profile.id
        VStack(alignment: .leading, spacing: 0) {
            Button { model.pickProfile(profile.id) } label: {
                HStack(spacing: 11) {
                    DeskMap(desks: model.setup.desks.map(\.frame), pieces: picture.placements.enumerated().reversed().compactMap { index, placement in
                        Arranger.frame(for: placement, in: model.setup).map { DeskMap.Piece(id: index, frame: $0) }
                    })
                    .frame(width: 60, height: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(profile.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1)
                        Text(detail(picture)).font(.system(size: 11.5)).foregroundStyle(picture.isExact ? Theme.tertiary : Theme.accent).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    PillButton(isBusy ? "Stop" : "Arrange") { isBusy ? model.stopArranging() : model.arrange(profile) }
                        .help(isBusy ? "Stops waiting for its windows" : "Opens its apps and sends every window to its place")
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 54)
                .background(isPicked || isHovered ? Theme.highlight : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(isPicked ? .isSelected : [])
            if isPicked {
                OptionMenu(choices).padding(.leading, 81).padding(.trailing, 10).padding(.top, 2).padding(.bottom, 10)
            }
        }
    }

    /// Whose windows it holds, or that its picture was made for another desk.
    private func detail(_ picture: (placements: [Placement], isExact: Bool)) -> String {
        guard !picture.placements.isEmpty else { return "Empty" }
        guard picture.isExact else { return "Saved on another desk" }
        // As many names as the line has room for, and how many more there are.
        let names = Arranger.apps(of: picture.placements).map(\.name)
        var shown: [String] = []
        for name in names where shown.isEmpty || (shown + [name]).joined(separator: ", ").count <= 24 { shown.append(name) }
        return shown.joined(separator: ", ") + (names.count > shown.count ? " +\(names.count - shown.count)" : "")
    }
}

/// The displays as they stand to each other, with rectangles where windows are.
struct DeskMap: View {
    struct Piece: Identifiable {
        let id: Int
        let frame: CGRect
        /// The app it belongs to, for its icon.
        var icon: String?
        var isLit = false
    }

    let desks: [CGRect]
    /// From the back to the front.
    let pieces: [Piece]
    var onPick: ((Int) -> Void)?

    var body: some View {
        let bounds = desks.reduce(CGRect.null) { $0.union($1) }
        GeometryReader { proxy in
            let scale = bounds.isNull || bounds.width <= 0 || bounds.height <= 0 ? 0 : min(proxy.size.width / bounds.width, proxy.size.height / bounds.height)
            let origin = CGPoint(x: (proxy.size.width - bounds.width * scale) / 2 - bounds.minX * scale, y: (proxy.size.height - bounds.height * scale) / 2 - bounds.minY * scale)
            ZStack(alignment: .topLeading) {
                ForEach(desks.indices, id: \.self) { index in
                    // A hair apart, so that two displays side by side read as two.
                    let rect = Self.place(desks[index], scale, origin).insetBy(dx: 1, dy: 1)
                    RoundedRectangle(cornerRadius: min(5, rect.height / 5), style: .continuous)
                        .fill(Theme.control)
                        .overlay { RoundedRectangle(cornerRadius: min(5, rect.height / 5), style: .continuous).strokeBorder(Theme.hairline) }
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
                ForEach(pieces) { piece in
                    let rect = Self.place(piece.frame, scale, origin).insetBy(dx: 0.5, dy: 0.5)
                    let corner = min(3, rect.height / 4)
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(piece.isLit ? AnyShapeStyle(Theme.signal.opacity(0.6)) : AnyShapeStyle(Theme.chrome))
                        .overlay { RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(piece.isLit ? Theme.accent : Theme.tertiary.opacity(0.45), lineWidth: 1) }
                        .overlay {
                            if let icon = piece.icon, !icon.isEmpty, rect.width >= 22, rect.height >= 18 {
                                FileIcon(icon).frame(width: 13, height: 13)
                            }
                        }
                        .frame(width: max(rect.width, 2), height: max(rect.height, 2))
                        .contentShape(Rectangle())
                        .onTapGesture { onPick?(piece.id) }
                        .allowsHitTesting(onPick != nil)
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
        }
        .aspectRatio(bounds.isNull || bounds.height <= 0 ? 2 : bounds.width / bounds.height, contentMode: .fit)
    }

    private static func place(_ rect: CGRect, _ scale: CGFloat, _ origin: CGPoint) -> CGRect {
        CGRect(x: rect.minX * scale + origin.x, y: rect.minY * scale + origin.y, width: rect.width * scale, height: rect.height * scale)
    }
}

/// Every place a window can be sent to, each drawn as the part of a display it takes.
private struct TilePicker: View {
    let model: WindowsModel

    private static let rows: [[Tile]] = [
        [.leftHalf, .rightHalf, .topHalf, .bottomHalf, .topLeft, .topRight, .bottomLeft, .bottomRight],
        [.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds, .maximize, .center],
    ]

    var body: some View {
        let isUpright = model.target.flatMap { model.setup.desk(for: $0.frame) }.map { $0.visible.height > $0.visible.width } ?? false
        VStack(spacing: 6) {
            ForEach(Self.rows.indices, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(Self.rows[row], id: \.self) { tile in
                        TileButton(label: tile.title, isEnabled: model.target != nil) { model.send(tile) } glyph: {
                            TileGlyph(share: tile.share(isUpright: isUpright) ?? CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6))
                        }
                    }
                    if row == 1 {
                        TileButton(label: "To the next display", isEnabled: model.target != nil && model.setup.desks.count > 1) { model.hop(1) } glyph: {
                            Image(systemName: "arrow.right.to.line").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                        }
                    }
                }
            }
        }
    }
}

private struct TileButton<Glyph: View>: View {
    let label: String
    let isEnabled: Bool
    let action: () -> Void
    @ViewBuilder let glyph: Glyph

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            glyph
                .frame(width: 36, height: 28)
                .background(isHovered ? Theme.highlight : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressable())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
        .keyTarget(.rounded(8), activate: action)
    }
}

/// A display in small, with the part a place takes filled in.
private struct TileGlyph: View {
    let share: CGRect

    var body: some View {
        let size = CGSize(width: 28, height: 19)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.control)
            RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.tertiary.opacity(0.5), lineWidth: 1)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Theme.accent)
                .frame(width: max((size.width - 4) * share.width - 1, 2), height: max((size.height - 4) * share.height - 1, 2))
                .offset(x: 2.5 + (size.width - 4) * share.minX, y: 2.5 + (size.height - 4) * share.minY)
        }
        .frame(width: size.width, height: size.height)
    }
}
