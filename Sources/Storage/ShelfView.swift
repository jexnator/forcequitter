import DesignKit
import StorageCore
import SwiftUI

/// One shelf closer up: every single thing on it with its own tick, by kind, and the button that
/// cleans what is ticked here and nothing else.
struct ShelfView: View {
    let model: StorageModel
    let shelf: Shelf

    var body: some View {
        let sweep = model.sweep, piles = (sweep.finds[shelf] ?? []).filter { !sweep.items(of: $0).isEmpty }
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                PillButton("All finds", symbol: "chevron.left") { sweep.close() }.help("Back to all of them (Esc)")
                Spacer(minLength: 4)
                NextStep(model: model, shelf: shelf)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)
            if piles.isEmpty {
                EmptyState("No match for “\(sweep.filter)”.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(piles) { pile in
                            SectionTitle(pile.kind.title) {
                                HStack(spacing: 11) {
                                    Size(bytes: pile.bytes)
                                    if pile.kind.fate != .kept {
                                        let ticks = sweep.ticks(of: pile)
                                        TickButton(isOn: ticks != .none, isPartly: ticks == .some, label: pile.kind.title) { sweep.toggle(pile) }
                                    }
                                }
                            }
                            Text(pile.kind.detail.holdingUnits).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 10).padding(.bottom, 4)
                            if pile.kind == .duplicates {
                                ForEach(Pile(kind: pile.kind, items: sweep.items(of: pile), roots: []).copies, id: \.first?.id) { CopiesRow(model: model, pile: pile, copies: $0) }
                            } else {
                                ForEach(sweep.items(of: pile)) { ItemRow(model: model, pile: pile, item: $0) }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 14)
                }
            }
        }
    }
}

/// Something that can go: what it is, where it lies or when it was last used, and its size.
private struct ItemRow: View {
    let model: StorageModel
    let pile: Pile
    let item: Junk
    @State private var isHovered = false

    var body: some View {
        let sweep = model.sweep, isOffered = sweep.isOffered(item, pile), isOn = sweep.ticked.contains(item.id), detail = sweep.detail(of: item, in: pile)
        let last = item.last?.text(now: model.ground.world.now())
        ListRow(title: item.title, detail: detail, detailTint: item.warning == nil ? Theme.tertiary : Theme.accent) {
            PlaceIcon(isHovered: isHovered, reveal: { model.ground.world.reveal(item.url) }) { icon }
        } trailing: {
            // What this app threw away knows where it came from.
            if isHovered, let thrown = model.bin.thrown[item.id] {
                PillButton("Put back") { model.bin.putBack(thrown) }
            } else {
                Size(bytes: item.bytes, isLit: isOn, note: sweep.age(of: item, in: pile))
            }
            if let remedy { PillButton(remedy.title, action: remedy.run).help(remedy.help) } else { Tick(isOn: isOn, isLocked: !isOffered) }
        }
        .onTapGesture(perform: act)
        .onHover { isHovered = $0 }
        .keyTarget(.rounded(8), activate: act)
        .help([item.url.path, last].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.title, Bytes.text(item.bytes), detail, last == detail ? nil : last, remedy?.help].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { if let remedy { remedy.run() } else { act() } }
        .accessibilityAction(named: "Show in Finder") { model.ground.world.reveal(item.url) }
    }

    /// What has to happen before this can go, where a tick is not enough.
    private var remedy: (title: String, help: String, run: () -> Void)? {
        guard case .app(let app) = item.owner else { return nil }
        return switch pile.kind {
        case .inUse: ("Quit", "Once \(app.name) is closed, its caches can go", { model.sweep.quit(app) })
        case .others: ("Uninstall…", "Shows what goes, and the way to the Finder", { model.visit("apps" + app.url.path) })
        default: nil
        }
    }

    /// A click anywhere on the row ticks it. An app is not quit by a click beside its button.
    private func act() {
        if pile.kind == .others { remedy?.run() } else { model.sweep.toggle(item, in: pile) }
    }

    /// The app something belongs to, the file as the Finder shows it, or the sign of its kind.
    @ViewBuilder private var icon: some View {
        if case .app(let app) = item.owner {
            FileIcon(app.url.path)
        } else if [Kind.installers, .downloads, .old, .large, .trash].contains(pile.kind) {
            FileIcon(item.url.path)
        } else {
            SymbolIcon(pile.kind == .caches || pile.kind == .inUse ? "folder" : pile.kind.symbol)
        }
    }
}

/// Files with the same content: what they are, and one line for each place it lies in.
private struct CopiesRow: View {
    let model: StorageModel
    let pile: Pile
    let copies: [Junk]

    var body: some View {
        let first = copies[0], hasTicks = copies.contains { model.sweep.ticked.contains($0.id) }
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                FileIcon(first.url.path).frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(first.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary).truncationMode(.middle)
                    Text("\(copies.count) copies, \(Bytes.text(first.bytes)) each").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            ForEach(copies) { CopyRow(model: model, pile: pile, item: $0, staysBehind: hasTicks) }
        }
        .padding(.bottom, 6)
    }
}

private struct CopyRow: View {
    let model: StorageModel
    let pile: Pile
    let item: Junk
    /// Others of its kind go: this one, without a tick, is the one that stays.
    let staysBehind: Bool
    @State private var isHovered = false

    var body: some View {
        let sweep = model.sweep, isOn = sweep.ticked.contains(item.id), last = item.last?.text(now: model.ground.world.now()) ?? ""
        HStack(spacing: 9) {
            PlaceIcon(isHovered: isHovered, reveal: { model.ground.world.reveal(item.url) }) {
                Image(systemName: "folder").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
            }
            .frame(width: 30, height: 30)
            .padding(.trailing, 2)
            Text(item.place).font(.system(size: 12.5)).foregroundStyle(Theme.secondary).truncationMode(.middle)
            Spacer(minLength: 4)
            if staysBehind, !isOn { Tag("stays") } else { Text(last).font(.system(size: 11)).foregroundStyle(Theme.tertiary) }
            Tick(isOn: isOn)
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(isHovered ? Theme.highlight : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { sweep.toggle(item, in: pile) }
        .onHover { isHovered = $0 }
        .keyTarget(.rounded(6), activate: { sweep.toggle(item, in: pile) })
        .help("\(item.url.path)\n\(last)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title) in \(item.place), \(last)\(staysBehind && !isOn ? ", stays" : "")")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { sweep.toggle(item, in: pile) }
        .accessibilityAction(named: "Show in Finder") { model.ground.world.reveal(item.url) }
    }
}
