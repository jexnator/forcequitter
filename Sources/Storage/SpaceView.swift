import DesignKit
import StorageCore
import SwiftUI

/// The Space page: where the room on the disk went. A folder is drawn as tiles and listed as
/// rows, and both lead into the folders in it.
struct SpaceView: View {
    let model: StorageModel
    /// What the pointer is on, as a tile or as a row: the other one lights up with it.
    @State private var lit: Node.ID?

    var body: some View {
        let atlas = model.atlas
        VStack(spacing: 0) {
            OutcomeCard(bin: model.bin)
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(spacing: 8) {
                        if atlas.map == nil || atlas.isLooking { DiskMeter(ground: model.ground) }
                        if atlas.isLooking {
                            ListRow(title: "Looking", detail: atlas.progress.map { $0.place.isEmpty ? "Just started" : "Now in \($0.place)" } ?? "Just started") {
                                SymbolIcon("magnifyingglass")
                            } trailing: {
                                PillButton("Stop") { atlas.stop() }
                            }
                        } else if let folder = atlas.shown {
                            shown(folder)
                            SectionTitle("Look again").frame(maxWidth: .infinity, alignment: .leading)
                            places
                        } else {
                            places
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .onChange(of: atlas.picked) { if let node = atlas.pickedNode { scroller.scrollTo(node.id) } }
                .onChange(of: atlas.trail.count) { scroller.scrollTo(Trail.top) }
            }
        }
    }

    @ViewBuilder private func shown(_ folder: Node) -> some View {
        let atlas = model.atlas
        Trail(atlas: atlas).id(Trail.top)
        if folder.bytes > 0 { TreemapView(atlas: atlas, folder: folder, lit: $lit) }
        VStack(spacing: 0) {
            ForEach(folder.children) { node in
                NodeRow(model: model, node: node, whole: folder.bytes, isLit: lit == node.id || atlas.pickedNode === node) { lit = $0 ? node.id : lit == node.id ? nil : lit }
            }
            if folder.rest > 0, !folder.children.isEmpty {
                ListRow(title: "Smaller things", detail: "Files under 16 MB, folders under 1 MB") {
                    SymbolIcon("ellipsis")
                } trailing: {
                    // In one column with the sizes above, which have a sign for the way in beside them.
                    Size(bytes: folder.rest).padding(.trailing, 14)
                }
            }
            if folder.children.isEmpty { EmptyState(folder.isShut ? "macOS keeps this folder shut." : "Nothing large in here.").padding(.vertical, 24) }
            if let shut = atlas.map?.shut, !shut.isEmpty, atlas.trail.count == 1 {
                // With the whole disk open, what stays shut is not the user's to read at all.
                ListRow(title: shut.count == 1 ? "1 folder stayed shut" : "\(shut.count) folders stayed shut",
                        detail: "The system's own, or another user's: " + shut.prefix(3).joined(separator: ", "), detailLines: 2) {
                    SymbolIcon("lock")
                } trailing: {}
            }
        }
        // The pointer lights a whole row, its text stands where that of the cards does.
        .padding(.horizontal, -4)
    }

    /// The two places a look can start from, and whether it goes into cloud folders.
    private var places: some View {
        VStack(spacing: 0) {
            ListRow(title: "Your home folder", detail: "Everything of yours") {
                SymbolIcon("house")
            } trailing: {
                PillButton("Look") { model.atlas.look(at: model.ground.world.home) }
            }
            ListRow(title: "The whole disk", detail: "Apps and every user as well") {
                SymbolIcon("internaldrive")
            } trailing: {
                PillButton("Look") { model.atlas.look(at: model.ground.world.disk) }
            }
            ListRow(title: "Count cloud folders", detail: "Only what iCloud Drive and other services keep on this Mac", detailLines: 2) {
                SymbolIcon("icloud")
            } trailing: {
                Toggle("Count cloud folders", isOn: Binding(get: { model.ground.settings.countsClouds }, set: { model.setCountsClouds($0) })).toggleStyle(SwitchStyle())
            }
        }
        .padding(.horizontal, -4)
    }
}

/// The way from the folder that was looked at down to the one that is shown; a click leads back up.
private struct Trail: View {
    static let top = "trail"
    let atlas: Atlas

    var body: some View {
        Flow(spacing: 4) {
            ForEach(Array(atlas.trail.enumerated()), id: \.offset) { depth, node in
                let isLast = depth == atlas.trail.count - 1
                HStack(spacing: 4) {
                    Button { atlas.leave(to: depth) } label: {
                        Text(atlas.name(of: node)).font(.system(size: 12, weight: isLast ? .semibold : .regular)).foregroundStyle(isLast ? Theme.primary : Theme.accent).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .disabled(isLast)
                    if !isLast { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.tertiary) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

/// What a folder holds as tiles: each as large as its share, the largest strongest.
private struct TreemapView: View {
    let atlas: Atlas
    let folder: Node
    @Binding var lit: Node.ID?

    var body: some View {
        // Tiles that would be thinner than a hair are left to the rest.
        let nodes = Array(folder.children.prefix(60)), rest = folder.bytes - nodes.reduce(0) { $0 + $1.bytes }
        GeometryReader { proxy in
            let tiles = Treemap.tiles(for: nodes.map { Double($0.bytes) } + [Double(max(rest, 0))], in: CGRect(origin: .zero, size: proxy.size))
            ZStack(alignment: .topLeading) {
                ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                    let tile = tiles[index].insetBy(dx: 1, dy: 1), strength = 0.92 - 0.7 * Double(index) / Double(max(nodes.count - 1, 1))
                    if tile.width >= 2, tile.height >= 2 {
                        Button { atlas.enter(node) } label: { face(node, tile.size, max(strength, 0.2)) }
                            .buttonStyle(.plain)
                            .onHover { lit = $0 ? node.id : lit == node.id ? nil : lit }
                            .frame(width: tile.width, height: tile.height)
                            .offset(x: tile.minX, y: tile.minY)
                            .help("\(node.name): \(Bytes.text(node.bytes))")
                            .accessibilityLabel("\(node.name), \(Bytes.text(node.bytes))")
                    }
                }
                if let tile = tiles.last?.insetBy(dx: 1, dy: 1), tile.width >= 2, tile.height >= 2 {
                    RoundedRectangle(cornerRadius: min(5, tile.height / 3), style: .continuous)
                        .fill(Theme.control)
                        .frame(width: tile.width, height: tile.height)
                        .offset(x: tile.minX, y: tile.minY)
                        .help("Smaller things: \(Bytes.text(rest))")
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func face(_ node: Node, _ size: CGSize, _ strength: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: min(5, size.height / 3), style: .continuous)
        return shape.fill(Theme.signal.opacity(strength))
            .overlay { if lit == node.id { shape.strokeBorder(Theme.primary, lineWidth: 1.5) } }
            .overlay(alignment: .topLeading) {
                if size.width >= 58, size.height >= 32 {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(node.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        Text(Bytes.text(node.bytes)).font(.system(size: 10).monospacedDigit()).opacity(0.85)
                    }
                    .foregroundStyle(strength > 0.5 ? Theme.onSignal : Theme.primary)
                    .padding(.horizontal, 6).padding(.vertical, 4)
                }
            }
            .contentShape(Rectangle())
    }
}

/// A folder or a large file: how much it takes, as a number and as its share of what holds it.
/// Under the pointer the share makes room for the way to the Trash.
private struct NodeRow: View {
    let model: StorageModel
    let node: Node
    let whole: Int64
    let isLit: Bool
    let onHover: (Bool) -> Void
    @State private var isHovered = false

    var body: some View {
        let atlas = model.atlas, canEnter = atlas.canEnter(node)
        ListRow(title: node.name, detail: node.isCloud ? "Cloud folder, not counted" : node.isShut ? "macOS keeps it shut" : Atlas.percent(node.bytes, of: whole), isLit: isLit) {
            PlaceIcon(isHovered: isHovered, reveal: { atlas.reveal(node) }) {
                SymbolIcon(node.isCloud ? "icloud.slash" : node.isShut ? "lock" : node.isFolder ? "folder" : "doc")
            }
        } trailing: {
            // A cloud folder that was stayed out of has no size to show: a nought would be a claim.
            if !node.isCloud {
                HStack(spacing: 8) {
                    if isHovered, atlas.canTrash(node) {
                        Orb("trash", label: atlas.app(node) == nil ? "Move to the Trash" : "Uninstall it", size: 28, fill: Theme.control) { throwAway() }.frame(width: 54, alignment: .trailing)
                    } else {
                        Meter(whole > 0 ? Double(node.bytes) / Double(whole) : 0, tint: Theme.accent).frame(width: 54)
                    }
                    Text(Bytes.text(node.bytes)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(Theme.secondary).frame(minWidth: 56, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.tertiary).frame(width: 6).opacity(canEnter ? 1 : 0)
                }
            }
        }
        // Not a button: that would keep the clicks on the two inside of it to itself.
        .onTapGesture { canEnter ? atlas.enter(node) : atlas.pick(node) }
        .onHover {
            isHovered = $0
            onHover($0)
        }
        .contextMenu {
            Button("Show in Finder") { atlas.reveal(node) }
            if atlas.canTrash(node) { Button(atlas.app(node) == nil ? "Move to Trash" : "Uninstall…") { throwAway() } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(node.name), \(node.isCloud ? "cloud folder, not counted" : Bytes.text(node.bytes))")
        .accessibilityAddTraits(isLit ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { canEnter ? atlas.enter(node) : atlas.pick(node) }
        .accessibilityAction(named: "Show in Finder") { atlas.reveal(node) }
        .accessibilityAction(named: "Move to Trash") { throwAway() }
    }

    /// An app goes from the page that knows what it left behind.
    private func throwAway() {
        if let app = model.atlas.app(node) { model.visit("apps" + app.path) } else { model.atlas.trash(node) }
    }
}
