import DesignKit
import StorageCore
import SwiftUI

struct StorageView: View {
    let model: StorageModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if !model.isWholeDiskOpen {
                    gate
                } else {
                    switch model.area {
                    case .space: space
                    case .clean: clean
                    case .apps: apps
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    /// How full the disk is: the one thing macOS tells any app.
    @ViewBuilder private var fill: some View {
        if let volume = model.volume, volume.total > 0 {
            Readout(title: "This Mac's disk", value: "\(Bytes.text(volume.free)) free") {
                Meter(Double(volume.total - volume.free) / Double(volume.total), tint: Theme.accent)
            }
        }
    }

    // MARK: Access

    /// What every page shows while macOS keeps the disk shut: why Storage waits, and the way
    /// to the one switch. The button is in the headline above and under Return.
    @ViewBuilder private var gate: some View {
        fill
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 11) {
                    SymbolIcon("lock.shield")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("One switch instead of many questions").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary)
                        Text("Full Disk Access").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                    }
                }
                Text("Storage reads what every app keeps, and Desktop, Documents and Downloads. macOS would ask for each of them, app by app. So Storage looks at nothing until the one switch is on that covers them all.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 7) {
                    step(1, "Open Privacy & Security › Full Disk Access")
                    step(2, "Turn on Forcequitter")
                    step(3, "Let macOS reopen it")
                }
            }
            .padding(4)
        }
        .accessibilityElement(children: .combine)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(spacing: 9) {
            Text("\(number)").font(.system(size: 10.5, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.secondary)
                .frame(width: 19, height: 19).background(Theme.control, in: Circle())
            Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.primary)
        }
    }

    // MARK: Space

    @ViewBuilder private var space: some View {
        fill
        if model.isScanning {
            ListRow(title: "Looking", detail: model.progress.place.isEmpty ? "Just started" : "Now in \(model.progress.place)") {
                SymbolIcon("magnifyingglass")
            } trailing: {
                PillButton("Stop") { model.stopLooking() }
            }
        } else if let folder = model.shown, let map = model.map {
            Trail(model: model)
            if folder.bytes > 0 { TreemapView(model: model, folder: folder) }
            ForEach(Array(folder.children.enumerated()), id: \.element.id) { index, node in
                NodeRow(model: model, node: node, whole: folder.bytes, isPicked: model.picked == index)
            }
            if folder.rest > 0, !folder.children.isEmpty {
                ListRow(title: "Smaller things", detail: "Files under 16 MB, folders under 1 MB") {
                    SymbolIcon("ellipsis")
                } trailing: {
                    Text(Bytes.text(folder.rest)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(Theme.secondary)
                }
            }
            if folder.children.isEmpty { EmptyState(folder.isShut ? "macOS keeps this folder shut." : "Nothing large in here.").padding(.vertical, 24) }
            if !map.shut.isEmpty, model.trail.count == 1 {
                // With the whole disk open, what stays shut is not the user's to read at all.
                ListRow(title: map.shut.count == 1 ? "1 folder stayed shut" : "\(map.shut.count) folders stayed shut",
                        detail: "The system's own, or another user's: " + map.shut.prefix(3).joined(separator: ", "), detailLines: 2) {
                    SymbolIcon("lock")
                } trailing: {}
            }
            places(again: true)
        } else {
            places(again: false)
        }
    }

    /// The two places a look can start from, and whether it goes into cloud folders.
    @ViewBuilder private func places(again: Bool) -> some View {
        if again { SectionTitle("Look again").frame(maxWidth: .infinity, alignment: .leading) }
        ListRow(title: "Your home folder", detail: "Everything of yours") {
            SymbolIcon("house")
        } trailing: {
            PillButton("Look") { model.look(at: model.homeFolder) }
        }
        ListRow(title: "The whole disk", detail: "Apps and every user as well") {
            SymbolIcon("internaldrive")
        } trailing: {
            PillButton("Look") { model.look(at: model.diskFolder) }
        }
        ListRow(title: "Count cloud folders", detail: "Only what OneDrive, iCloud Drive and the like keep on this Mac", detailLines: 2) {
            SymbolIcon("icloud")
        } trailing: {
            Toggle("Count cloud folders", isOn: Binding(get: { model.settings.countsClouds }, set: { model.setCountsClouds($0) })).toggleStyle(SwitchStyle())
        }
    }

    // MARK: Clean

    @ViewBuilder private var clean: some View {
        if let piles = model.piles {
            if piles.isEmpty { EmptyState("Nothing on this Mac that is worth cleaning.").padding(.vertical, 30) }
            ForEach(piles) { pile in PileRow(model: model, pile: pile) }
            skipsTrash
        } else {
            EmptyState(model.isSurveying ? "Adding it up." : "Caches, build data, downloads of package managers, old logs: things that come back by themselves.\n\nPress Return for a look. It changes nothing.")
                .padding(.vertical, 30)
        }
    }

    private var skipsTrash: some View {
        ListRow(title: "Skip the Trash", detail: "Frees the room at once. Nothing can be brought back") {
            SymbolIcon("trash.slash")
        } trailing: {
            Toggle("Skip the Trash", isOn: Binding(get: { model.settings.skipsTrash }, set: { model.setSkipsTrash($0) })).toggleStyle(SwitchStyle())
        }
    }

    // MARK: Apps

    @ViewBuilder private var apps: some View {
        let apps = model.listed
        if apps.isEmpty {
            EmptyState(model.apps.isEmpty ? "Reading the apps." : "No app of that name.").padding(.vertical, 30)
        }
        ForEach(apps) { app in AppRow(model: model, app: app) }
        if model.chosen != nil { skipsTrash }
    }
}

/// The way from the folder that was looked at down to the one that is shown; a press leads back up.
private struct Trail: View {
    let model: StorageModel

    var body: some View {
        Flow(spacing: 4) {
            ForEach(Array(model.trail.enumerated()), id: \.offset) { depth, node in
                let isLast = depth == model.trail.count - 1
                HStack(spacing: 4) {
                    Button { model.leave(to: depth) } label: {
                        Text(node.name).font(.system(size: 12, weight: isLast ? .semibold : .regular)).foregroundStyle(isLast ? Theme.primary : Theme.accent).lineLimit(1)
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
    let model: StorageModel
    let folder: Node

    var body: some View {
        // Tiles that would be thinner than a hair are left to the rest.
        let nodes = Array(folder.children.prefix(60)), rest = folder.bytes - nodes.reduce(0) { $0 + $1.bytes }
        GeometryReader { proxy in
            let tiles = Treemap.tiles(for: nodes.map { Double($0.bytes) } + [Double(max(rest, 0))], in: CGRect(origin: .zero, size: proxy.size))
            ZStack(alignment: .topLeading) {
                ForEach(Array(nodes.enumerated()), id: \.offset) { index, node in
                    let tile = tiles[index].insetBy(dx: 1, dy: 1), strength = 0.92 - 0.7 * Double(index) / Double(max(nodes.count - 1, 1))
                    if tile.width >= 2, tile.height >= 2 {
                        Button { model.enter(node) } label: {
                            RoundedRectangle(cornerRadius: min(5, tile.height / 3), style: .continuous)
                                .fill(Theme.signal.opacity(max(strength, 0.2)))
                                .overlay(alignment: .topLeading) {
                                    if tile.width >= 58, tile.height >= 32 {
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
                        .buttonStyle(.plain)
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
}

/// A folder or a large file: how much it takes, as a number and as its share of what holds it.
private struct NodeRow: View {
    let model: StorageModel
    let node: Node
    let whole: Int64
    let isPicked: Bool

    var body: some View {
        let canEnter = node.isFolder && !node.children.isEmpty
        Button { model.enter(node) } label: {
            ListRow(title: node.name, detail: node.isCloud ? "Cloud folder, not counted" : node.isShut ? "macOS keeps it shut" : StorageModel.percent(node.bytes, of: whole),
                    isLit: isPicked) {
                SymbolIcon(node.isCloud ? "icloud.slash" : node.isShut ? "lock" : node.isFolder ? "folder" : "doc")
            } trailing: {
                // A cloud folder that was stayed out of has no size to show: a nought would be a claim.
                if !node.isCloud {
                    HStack(spacing: 8) {
                        Meter(whole > 0 ? Double(node.bytes) / Double(whole) : 0, tint: Theme.accent).frame(width: 54)
                        Text(Bytes.text(node.bytes)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(Theme.secondary).frame(minWidth: 62, alignment: .trailing)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.tertiary).opacity(canEnter ? 1 : 0)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .contextMenu {
            Button("Show in Finder") { model.reveal(node) }
            Button("Move to Trash") { model.trash(node) }
        }
    }
}

/// One kind of thing that can go: ticked or not, how much it is, and what exactly it is made of.
private struct PileRow: View {
    let model: StorageModel
    let pile: Pile

    var body: some View {
        let isOpen = model.opened.contains(pile.id), isTicked = model.ticked.contains(pile.id)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button { model.toggle(pile) } label: { Tick(isOn: isTicked, isLocked: pile.source.isShownOnly).frame(width: 30, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .help(pile.source.isShownOnly ? "Shown only: what is in it would be lost" : isTicked ? "Goes with the next cleaning" : "Stays")
                    .accessibilityLabel(pile.source.isShownOnly ? "\(pile.source.title), shown only" : "\(pile.source.title), \(isTicked ? "ticked" : "not ticked")")
                Button { model.toggleOpen(pile) } label: {
                    ListRow(title: pile.source.title, detail: pile.source.detail, detailLines: 2, isLit: isOpen) {
                        SymbolIcon(pile.source.symbol)
                    } trailing: {
                        HStack(spacing: 6) {
                            Text(Bytes.text(pile.bytes)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(isTicked ? Theme.primary : Theme.tertiary)
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.tertiary).rotationEffect(.degrees(isOpen ? 180 : 0))
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            if isOpen {
                // Exactly what goes, largest first: the dry run.
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(pile.items.prefix(8)) { item in
                        HStack(spacing: 8) {
                            Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(Bytes.text(item.bytes)).monospacedDigit()
                        }
                        .contextMenu { Button("Show in Finder") { model.reveal(item.url) } }
                    }
                    if pile.items.count > 8 {
                        Text("and \(pile.items.count - 8) more, \(Bytes.text(pile.items.dropFirst(8).reduce(0) { $0 + $1.bytes })) together")
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.tertiary)
                .padding(.leading, 85).padding(.trailing, 14).padding(.top, 2).padding(.bottom, 10)
            }
        }
    }
}

/// An app, and once it is picked, everything that would go with it.
private struct AppRow: View {
    let model: StorageModel
    let app: AppBundle

    var body: some View {
        let isPicked = model.chosen == app.id
        VStack(alignment: .leading, spacing: 0) {
            Button { model.choose(app) } label: {
                ListRow(title: app.name, detail: app.version.isEmpty ? app.identifier : "\(app.version) · \(app.identifier)", isLit: isPicked) {
                    FileIcon(app.url.path)
                } trailing: {
                    Text(model.sizes[app.id].map(Bytes.text) ?? "").font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(Theme.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isPicked ? .isSelected : [])
            if isPicked { leftovers.padding(.leading, 51).padding(.trailing, 10).padding(.top, 2).padding(.bottom, 10) }
        }
    }

    @ViewBuilder private var leftovers: some View {
        if model.isLookingForLeftovers {
            Text("Looking through the Library.").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
        } else if model.leftovers.isEmpty {
            Text("It left nothing in the Library.").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(model.leftovers) { leftover in
                    let goes = !leftover.isSystemWide && !model.kept.contains(leftover.id)
                    Button { model.toggle(leftover) } label: {
                        HStack(spacing: 8) {
                            Tick(isOn: goes, isLocked: leftover.isSystemWide).scaleEffect(0.85)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(leftover.url.lastPathComponent).font(.system(size: 12)).foregroundStyle(goes ? Theme.primary : Theme.tertiary).lineLimit(1).truncationMode(.middle)
                                Text(leftover.isSystemWide ? "\(leftover.place), whole Mac: Finder only" : leftover.place)
                                    .font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Text(Bytes.text(leftover.bytes)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(leftover.isSystemWide ? "It lies in the Library of the whole Mac. The Finder removes it with your password." : leftover.url.path)
                    .contextMenu { Button("Show in Finder") { model.reveal(leftover.url) } }
                    .accessibilityLabel("\(leftover.url.lastPathComponent), \(leftover.place), \(goes ? "goes" : "stays")")
                }
            }
            if model.isRunning(app) {
                PillButton("Quit \(app.name)") { model.quit(app) }.help("An app that runs writes its files right back").padding(.top, 6)
            }
        }
    }
}
