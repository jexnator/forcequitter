import DesignKit
import SwiftUI
import WindowsCore

struct WindowsView: View {
    let model: WindowsModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 8) {
                    switch model.area {
                    case .profiles: profiles
                    case .places: places
                    }
                }
                .padding(.horizontal, 12)
            }
            // A margin of the list and not part of what it holds: a row that is brought to the
            // top keeps clear of the edge.
            .contentMargins(.vertical, 10, for: .scrollContent)
            // What a row unfolds is taller than the row: it comes up to where there is room for it.
            .onChange(of: model.picked) { _, picked in
                guard let picked else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { proxy.scrollTo(picked, anchor: .top) }
            }
            .onAppear { if let picked = model.picked { proxy.scrollTo(picked, anchor: .top) } }
        }
    }

    // MARK: Profiles

    @ViewBuilder private var profiles: some View {
        if model.profiles.isEmpty {
            GuideCard(symbol: "rectangle.3.group", title: "One profile per way of working",
                      subtitle: model.reachesEveryDesktop ? "Windows on every desktop" : "Windows on this desktop",
                      steps: ["Place your windows the way you work", "Press + below and give it a name", "Later, Arrange brings every app and window back"])
        }
        ForEach(model.profiles) { profile in
            ProfileRow(model: model, profile: profile)
        }
    }

    // MARK: Single windows

    @ViewBuilder private var places: some View {
        Card {
            VStack(spacing: 12) {
                DeskMap(desks: model.setup.desks.map(\.frame), pieces: model.windows.reversed().filter { !$0.isMinimized }.map { window in
                    DeskMap.Piece(id: window.ticket, frame: window.frame, icon: window.appPath, label: window.appName, isLit: window.ticket == model.target?.ticket)
                }, ghost: model.pointed.flatMap(model.destination), onPick: { model.pick($0) })
                    .frame(maxHeight: 150)
                    .accessibilityHidden(true)
                PlacePicker(model: model)
                PlaceLine(model: model)
            }
        }
        if !model.windows.isEmpty { SectionTitle("Pick a window").frame(maxWidth: .infinity, alignment: .leading) }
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

// MARK: - Profiles

/// A profile: a small picture of where its windows go on the desk at hand, and what to do with it.
private struct ProfileRow: View {
    let model: WindowsModel
    let profile: Profile

    @State private var isHovered = false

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
                    UnfoldMark(isOpen: isPicked).padding(.leading, 2)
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
                VStack(alignment: .leading, spacing: 10) {
                    sheets(isExact: picture.isExact)
                    OptionMenu(choices(isExact: picture.isExact))
                }
                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 10)
            }
        }
    }

    /// Whose windows it holds, or that its picture was made for another desk.
    private func detail(_ picture: (placements: [Placement], isExact: Bool)) -> String {
        guard !picture.placements.isEmpty else { return "Empty" }
        guard picture.isExact else { return "Saved on another desk" }
        // As many names as the line has room for, and how many more there are.
        let names = Arranger.apps(of: picture.placements).map(\.name), start = model.comesBack(profile) ? "Automatic · " : ""
        var shown: [String] = []
        for name in names where shown.isEmpty || (shown + [name]).joined(separator: ", ").count <= 24 - start.count { shown.append(name) }
        return start + shown.joined(separator: ", ") + (names.count > shown.count ? " +\(names.count - shown.count)" : "")
    }

    /// One picture per desktop. Those of one display carry its name and, if there are several,
    /// their number.
    private func sheets(isExact: Bool) -> some View {
        let sheets = model.sheets(of: profile)
        return Flow(spacing: 10, isTopAligned: true) {
            ForEach(sheets) { sheet in
                let own = sheets.filter { $0.desk == sheet.desk }
                let number = own.count > 1 ? own.firstIndex { $0.id == sheet.id }.map { "Desktop \($0 + 1)" } : nil
                let name = model.setup.desks.count > 1 ? sheet.desk.name : nil
                SheetView(sheet: sheet, caption: [number, name].compactMap { $0 }.joined(separator: " · "), path: model.path,
                          onRemove: isExact ? { model.leaveOut($0, of: profile) } : nil)
            }
        }
    }

    /// What can be done with the profile, unfolded under it as a menu.
    private func choices(isExact: Bool) -> [Option] {
        var choices: [Option] = []
        if model.canTakeBack(profile) {
            choices.append(Option("Put the windows back", symbol: "arrow.uturn.backward", note: "As they were before", help: "Every window goes back to where it was before \(profile.name)") {
                model.takeBack()
            })
        }
        if isExact {
            choices.append(Option("Arrange when this desk is back", symbol: "display.and.arrow.down",
                                  help: "Goes into place by itself whenever these displays are connected again. Closed apps stay closed.", isOn: model.comesBack(profile)) {
                model.setComesBack(!model.comesBack(profile), profile)
            })
        }
        choices.append(Option(isExact ? "Save again" : "Save for this desk", symbol: "arrow.triangle.2.circlepath",
                              note: isExact && model.lacksDesktops(profile) ? "Adds their desktops" : "As they are now",
                              help: isExact ? "Takes the windows as they are now as its picture for this desk" : "Takes the windows as they are now for this desk. The picture for the other desk stays.") {
            model.keep(as: profile.name)
        })
        // Only where macOS hands out one desktop at a time is a profile built up desktop by desktop.
        if !model.reachesEveryDesktop {
            choices.append(Option("Add this desktop", symbol: "plus.rectangle.on.rectangle", help: "Adds the windows of the desktop in front to what it already holds") {
                model.add(to: profile)
            })
        }
        choices.append(Option("Keys", symbol: "command", note: model.isWaitingForKeys(of: profile) ? "Press them now" : model.keys(of: profile) ?? "None yet",
                              help: "Keys that put it in place from any app") { model.askForKeys(of: profile) })
        choices.append(Option("Rename", symbol: "pencil") { model.startRenaming(profile) })
        choices.append(Option("Delete", symbol: "trash", isGrave: true) { model.remove(profile) })
        return choices
    }
}

/// One desktop of a profile: its windows where they go, what it is called, and the windows that
/// lie behind others.
private struct SheetView: View {
    let sheet: WindowsModel.Sheet
    let caption: String
    let path: (String) -> String
    /// Takes a window out of the profile. Nil where that is not possible.
    let onRemove: ((Int) -> Void)?

    private static let height: CGFloat = 62, icon: CGFloat = 15

    var body: some View {
        let desk = sheet.desk.frame, scale = Self.height / max(desk.height, 1), width = max(desk.width * scale, 40)
        let pieces = sheet.windows.reversed().map { window in
            DeskMap.Piece(id: window.index, frame: window.frame, icon: path(window.placement.app), label: label(window.placement), isFaint: window.placement.isMinimized)
        }
        let spots = DeskMap.spots(of: pieces, for: Self.icon / scale), hidden = pieces.filter { spots[$0.id] == nil }
        VStack(alignment: .leading, spacing: 5) {
            DeskMap(desks: [desk], pieces: pieces, icon: Self.icon, onRemove: onRemove).frame(width: width, height: Self.height)
            if !caption.isEmpty {
                Text(caption).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1).frame(width: width, alignment: .leading)
            }
            if !hidden.isEmpty {
                Flow(spacing: 5) {
                    Text("Behind").font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
                    ForEach(hidden.reversed()) { piece in HiddenIcon(piece: piece, side: Self.icon, onRemove: onRemove.map { remove in { remove(piece.id) } }) }
                }
                .frame(width: width, alignment: .leading)
            }
        }
    }

    private func label(_ placement: Placement) -> String {
        [placement.appName, placement.title.isEmpty ? nil : placement.title, placement.isMinimized ? "minimized" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private struct HiddenIcon: View {
        let piece: DeskMap.Piece
        let side: CGFloat
        let onRemove: (() -> Void)?

        @State private var isHovered = false

        var body: some View {
            WindowIcon(piece: piece, side: side, isHovered: isHovered, onRemove: onRemove)
                .onHover { isHovered = $0 }
                .help(piece.label ?? "")
        }
    }
}

/// The icon of a window in a picture. Where the window can be left out, the pointer turns it
/// into the minus that does so.
private struct WindowIcon: View {
    let piece: DeskMap.Piece
    let side: CGFloat
    let isHovered: Bool
    let onRemove: (() -> Void)?

    var body: some View {
        if isHovered, let onRemove {
            Button(action: onRemove) {
                Text(Image(systemName: "minus")).font(.system(size: side * 0.6, weight: .bold)).foregroundStyle(.white)
                    .frame(width: side + 1, height: side + 1)
                    .background(Theme.signal, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Leave this window out")
            .accessibilityLabel("Leave \(piece.label ?? "this window") out")
        } else {
            FileIcon(piece.icon ?? "").frame(width: side, height: side)
        }
    }
}

// MARK: - The map

/// The displays as they stand to each other, with rectangles where windows are.
struct DeskMap: View {
    struct Piece: Identifiable {
        let id: Int
        let frame: CGRect
        /// The app it belongs to, for its icon.
        var icon: String?
        /// What it is, as its tooltip.
        var label: String?
        var isLit = false
        /// Minimized: it has a place, and is not to be seen in it.
        var isFaint = false
    }

    let desks: [CGRect]
    /// From the back to the front.
    let pieces: [Piece]
    /// Where a window would go, drawn over everything else.
    var ghost: CGRect?
    var icon: CGFloat = 13
    var onPick: ((Int) -> Void)?
    /// Takes a window off the picture.
    var onRemove: ((Int) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let bounds = desks.reduce(CGRect.null) { $0.union($1) }
        GeometryReader { proxy in
            let scale = bounds.isNull || bounds.width <= 0 || bounds.height <= 0 ? 0 : min(proxy.size.width / bounds.width, proxy.size.height / bounds.height)
            let origin = CGPoint(x: (proxy.size.width - bounds.width * scale) / 2 - bounds.minX * scale, y: (proxy.size.height - bounds.height * scale) / 2 - bounds.minY * scale)
            let spots = scale > 0 ? Self.spots(of: pieces, for: icon / scale) : [:]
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
                    PieceView(piece: piece, size: CGSize(width: max(rect.width, 2), height: max(rect.height, 2)), icon: icon,
                              spot: spots[piece.id].map { CGPoint(x: $0.x * scale + origin.x - rect.minX, y: $0.y * scale + origin.y - rect.minY) },
                              onPick: onPick.map { pick in { pick(piece.id) } }, onRemove: onRemove.map { remove in { remove(piece.id) } })
                        .offset(x: rect.minX, y: rect.minY)
                }
                if let ghost {
                    let rect = Self.place(ghost, scale, origin).insetBy(dx: 1, dy: 1), corner = min(4, rect.height / 4)
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(Theme.accent.opacity(0.22))
                        .overlay { RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) }
                        .frame(width: max(rect.width, 2), height: max(rect.height, 2))
                        .offset(x: rect.minX, y: rect.minY)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: ghost)
        }
        .aspectRatio(bounds.isNull || bounds.height <= 0 ? 2 : bounds.width / bounds.height, contentMode: .fit)
    }

    /// Where the icon of each window can be seen, by its id. A window without a spot lies behind others.
    static func spots(of pieces: [Piece], for side: CGFloat) -> [Int: CGPoint] {
        var spots: [Int: CGPoint] = [:]
        for (index, piece) in pieces.enumerated() where piece.icon != nil {
            spots[piece.id] = Arranger.spot(for: side, in: piece.frame, behind: pieces[(index + 1)...].map(\.frame))
        }
        return spots
    }

    private static func place(_ rect: CGRect, _ scale: CGFloat, _ origin: CGPoint) -> CGRect {
        CGRect(x: rect.minX * scale + origin.x, y: rect.minY * scale + origin.y, width: rect.width * scale, height: rect.height * scale)
    }

    private struct PieceView: View {
        let piece: Piece
        let size: CGSize
        let icon: CGFloat
        /// Where its icon goes, from its own corner. Nil if there is none, or no room for it.
        let spot: CGPoint?
        let onPick: (() -> Void)?
        let onRemove: (() -> Void)?

        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: min(3, size.height / 4), style: .continuous), isHot = isHovered && onRemove != nil
            shape
                .fill(piece.isLit ? AnyShapeStyle(Theme.signal.opacity(0.6)) : AnyShapeStyle(Theme.chrome))
                .overlay { shape.strokeBorder(piece.isLit || isHot ? Theme.accent : Theme.tertiary.opacity(0.45), lineWidth: 1) }
                .overlay { if let spot { WindowIcon(piece: piece, side: icon, isHovered: isHovered, onRemove: onRemove).position(spot) } }
                .frame(width: size.width, height: size.height)
                .opacity(piece.isFaint && !isHot ? 0.45 : 1)
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
                .onTapGesture { onPick?() }
                .allowsHitTesting(onPick != nil || onRemove != nil)
                .help(piece.label ?? "")
        }
    }
}

// MARK: - Places

/// Every place a window can be sent to, each drawn as the part of a display it takes. The
/// pointer on one shows on the map where it leads.
private struct PlacePicker: View {
    let model: WindowsModel

    private static let rows: [[WindowsModel.Place]] = [
        [Tile.leftHalf, .rightHalf, .topHalf, .bottomHalf, .topLeft, .topRight, .bottomLeft, .bottomRight].map { .tile($0) },
        [Tile.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds, .maximize, .center].map { .tile($0) } + [.display(1)],
    ]

    var body: some View {
        let isUpright = model.target.flatMap { model.setup.desk(for: $0.frame) }.map { $0.visible.height > $0.visible.width } ?? false
        VStack(spacing: 6) {
            ForEach(Self.rows.indices, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(Self.rows[row], id: \.self) { place in
                        PlaceButton(label: place.title, isEnabled: model.destination(of: place) != nil) { model.send(to: place) } onHover: { isInside in
                            if isInside { model.pointed = place } else if model.pointed == place { model.pointed = nil }
                        } glyph: {
                            switch place {
                            case .tile(let tile): TileGlyph(share: tile.share(isUpright: isUpright) ?? CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6))
                            case .display: TileGlyph(sign: "arrow.right")
                            }
                        }
                    }
                }
            }
        }
    }
}

/// What the place under the pointer is called and which keys lead there from any app. Without a
/// pointer on one, that there are such keys, and where to change them.
private struct PlaceLine: View {
    let model: WindowsModel

    var body: some View {
        HStack(spacing: 6) {
            if let place = model.pointed {
                Text(place.title).foregroundStyle(Theme.primary)
                if place.leadsOn { Text("again for two thirds, then a third").foregroundStyle(Theme.tertiary) }
                Spacer(minLength: 6)
                KeyCap(model.keys(of: place) ?? "no keys")
            } else {
                Text("Every place has keys, in any app.").foregroundStyle(Theme.tertiary)
                Spacer(minLength: 6)
                Button("Shortcuts", action: model.showShortcuts).buttonStyle(.plain).foregroundStyle(Theme.accent).keyTarget(.rounded(6), activate: model.showShortcuts)
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(height: 20)
    }
}

private struct PlaceButton<Glyph: View>: View {
    let label: String
    let isEnabled: Bool
    let action: () -> Void
    let onHover: (Bool) -> Void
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
        .onHover { isHovered = $0; onHover($0) }
        .accessibilityLabel(label)
        .keyTarget(.rounded(8), activate: action)
    }
}

private extension WindowsModel.Place {
    var title: String {
        switch self {
        case .tile(let tile): tile.title
        case .display: "To the next display"
        }
    }

    /// Asked for again, it leads on to other widths.
    var leadsOn: Bool {
        if case .tile(let tile) = self { tile.round.count > 1 } else { false }
    }
}
