import DesignKit
import StorageCore
import SwiftUI

/// The Clean page. The disk is a ring with the one button beside it, and below it stands what a
/// scan sorts its finds into. Before, during and after a scan it is the same page: the rows say
/// what is looked for, then fill one by one, then can be ticked and opened.
struct CleanView: View {
    let model: StorageModel

    var body: some View {
        if let shelf = model.sweep.shelf {
            ShelfView(model: model, shelf: shelf)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    DiskCard(model: model).padding(.horizontal, 4)
                    SectionTitle("Can go right away")
                    ForEach(Shelf.allCases.filter(\.isRemade)) { ShelfRow(sweep: model.sweep, shelf: $0) }
                    SectionTitle("Yours to decide")
                    ForEach(Shelf.allCases.filter { !$0.isRemade }) { ShelfRow(sweep: model.sweep, shelf: $0) }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
        }
    }
}

/// The disk as a ring: what is ticked, what else was found, what else is on it, and what is
/// free. The same colours stand beside it with their numbers, above the button for what comes next.
private struct DiskCard: View {
    let model: StorageModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias Part = (title: String, bytes: Int64, tint: Color)

    private static let side: CGFloat = 112

    var body: some View {
        let volume = model.ground.volume ?? (0, 0), arcs = arcs, whole = Double(max(volume.total, 1))
        Card {
            HStack(spacing: 18) {
                Ring(arcs.map { (share: Double($0.bytes) / whole, tint: $0.tint) }, width: 11) {
                    VStack(spacing: -1) {
                        // The number large, its unit small: "195" over "GB free".
                        let free = Bytes.text(volume.free).split(separator: " ")
                        Text(free.first ?? "").font(Theme.display(28).monospacedDigit()).foregroundStyle(Theme.primary).contentTransition(.numericText())
                        Text("\(free.last ?? "") free").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                    }
                }
                .frame(width: Self.side, height: Self.side)
                VStack(spacing: 7) {
                    ForEach(legend(of: arcs, free: volume.free), id: \.title) { line($0) }
                    Spacer(minLength: 0)
                    HStack(spacing: 6) { NextStep(model: model, isWide: true) }
                }
                .padding(.top, 2)
                .frame(maxWidth: .infinity)
            }
            .frame(height: Self.side)
            .padding(4)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: arcs.map(\.bytes))
    }

    /// Always the same three arcs, so that each one grows and shrinks in its place.
    private var arcs: [Part] {
        let sweep = model.sweep, volume = model.ground.volume ?? (0, 0), used = max(volume.total - volume.free, 0), all = sweep.bytes()
        let first = sweep.stage == .done ? model.bin.outcome?.trashed ?? 0 : sweep.selection().total, second = max(all - first, 0)
        let reached = sweep.isScanning && !sweep.isComparing ? min(sweep.progress?.bytes ?? 0, used) : used
        return [(sweep.stage == .done ? "In the Trash" : "Ticked", first, Theme.accent), ("Yours to decide", second, Theme.accent.opacity(0.4)),
                (sweep.isScanning ? "Looked at" : "Everything else", max(reached - first - second, 0), Theme.tertiary.opacity(0.45))]
    }

    /// Where nothing was found, or looked for yet, there is only what macOS says about the disk.
    private func legend(of arcs: [Part], free: Int64) -> [Part] {
        let sweep = model.sweep
        guard sweep.isScanning || arcs[0].bytes + arcs[1].bytes > 0 else { return [("In use", arcs[2].bytes, arcs[2].tint), ("Free", free, Theme.control)] }
        return sweep.stage == .done && arcs[0].bytes == 0 ? Array(arcs.dropFirst()) : arcs
    }

    private func line(_ part: Part) -> some View {
        HStack(spacing: 7) {
            Circle().fill(part.tint).overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 1)).frame(width: 9, height: 9)
            Text(part.title).font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
            Spacer(minLength: 4)
            Text(Bytes.text(part.bytes)).font(.system(size: 12.5, weight: .medium).monospacedDigit()).foregroundStyle(Theme.primary).contentTransition(.numericText())
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// The button for what comes next, on the page or on an open shelf.
struct NextStep: View {
    let model: StorageModel
    var shelf: Shelf?
    var isWide = false

    var body: some View {
        let sweep = model.sweep
        switch sweep.stage {
        case .idle: PillButton("Scan", isMain: true, isWide: isWide) { sweep.start() }
        case .scanning: PillButton("Stop", isWide: isWide) { sweep.stop() }
        case .cleaning: PillButton("Stop", isWide: isWide) { model.bin.stop() }
        case .done:
            if model.bin.outcome?.thrown.isEmpty == false { TrashButtons(bin: model.bin) } else if shelf == nil { again }
        case .found:
            let bytes = sweep.selection(on: shelf).total
            if bytes > 0 {
                PillButton(sweep.isArmed ? "Press again" : "Clean \(Bytes.text(bytes))", isMain: true, isWide: isWide) { sweep.clean(shelf) }
            } else if shelf == nil {
                again
            }
        }
    }

    /// Where nothing was found, looking again is all that is left to do.
    private var again: some View {
        PillButton("Scan again", isMain: model.sweep.stage == .found && model.sweep.bytes() == 0, isWide: isWide) { model.sweep.start() }
    }
}

/// What a scan looks for in one place, and what it found there.
private struct ShelfRow: View {
    let sweep: Sweep
    let shelf: Shelf
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let piles = sweep.finds[shelf], isFilled = piles?.isEmpty == false, bytes = sweep.bytes(on: shelf), ticks = sweep.ticks(of: shelf)
        let summary = sweep.summary(of: shelf)
        ListRow(title: shelf.title, detail: summary.first ?? shelf.detail, shorter: Array(summary.dropFirst())) {
            SymbolIcon(shelf.symbol)
        } trailing: {
            if let piles, isFilled {
                HStack(spacing: 5) {
                    Size(bytes: bytes > 0 ? bytes : piles.reduce(0) { $0 + $1.bytes }, isLit: ticks != .none)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.tertiary)
                }
                TickButton(isOn: ticks != .none, isPartly: ticks == .some, isLocked: bytes == 0, label: shelf.title) { sweep.toggle(shelf) }
            } else if piles != nil {
                Text("Nothing").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
            } else if sweep.isScanning {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.tertiary)
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
            }
        }
        // Not a button: that would keep the tick's clicks to itself.
        .onTapGesture { sweep.open(shelf) }
        .modifier(Opening(isOn: isFilled, title: shelf.title, detail: summary.first.map { "\(Bytes.text(bytes)), \($0)" } ?? shelf.detail) { sweep.open(shelf) })
    }

    /// A row that leads somewhere can be reached with the keys, and says so.
    private struct Opening: ViewModifier {
        let isOn: Bool
        let title: String
        let detail: String
        let open: () -> Void

        func body(content: Content) -> some View {
            if isOn {
                content.keyTarget(.rounded(8), activate: open).help("Shows every single thing")
                    .accessibilityElement(children: .contain).accessibilityLabel("\(title), \(detail)").accessibilityAddTraits(.isButton).accessibilityAction(.default, open)
            } else {
                content.accessibilityElement(children: .combine)
            }
        }
    }
}

/// A tick that is a button of its own on a row that does something else.
struct TickButton: View {
    let isOn: Bool
    var isPartly = false
    var isLocked = false
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Tick(isOn: isOn, isPartly: isPartly, isLocked: isLocked).padding(7).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .padding(-7)
            .disabled(isLocked)
            .keyTarget(activate: action)
            .help(isLocked ? "Shown only: Storage cannot clean it" : isOn ? "Take the ticks off" : "Tick what can go")
            .accessibilityLabel("\(label), \(isLocked ? "shown only" : isPartly ? "partly ticked" : isOn ? "ticked" : "not ticked")")
    }
}
