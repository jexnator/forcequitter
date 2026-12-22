import DesignKit
import StorageCore
import SwiftUI

struct StorageView: View {
    let model: StorageModel

    var body: some View {
        if model.ground.isWholeDiskOpen {
            switch model.area {
            case .clean: CleanView(model: model)
            case .space: SpaceView(model: model)
            case .apps: AppsView(model: model)
            }
        } else {
            gate
        }
    }

    /// What every page shows while macOS keeps the disk shut: why Storage waits, and the way
    /// to the one switch. The button is in the headline above and under Return.
    private var gate: some View {
        ScrollView {
            VStack(spacing: 8) {
                DiskMeter(ground: model.ground)
                GuideCard(symbol: "lock.shield", title: "One switch instead of many questions", subtitle: "Full Disk Access",
                          text: "Storage reads what every app keeps, and Desktop, Documents and Downloads. macOS would ask for each of them, app by app. So Storage looks at nothing until the one switch is on that covers them all.",
                          steps: ["Open Privacy & Security › Full Disk Access", "Turn on Forcequitter", "Let macOS reopen it"])
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }
}

/// How full the disk is, the one thing macOS tells any app.
struct DiskMeter: View {
    let ground: Ground

    var body: some View {
        if let volume = ground.volume, volume.total > 0 {
            Readout(title: "This Mac's disk", value: "\(Bytes.text(volume.free)) free") {
                Meter(Double(max(volume.total - volume.free, 0)) / Double(volume.total), tint: Theme.accent)
            }
        }
    }
}

/// A size at the end of a row, in one column down the page, over what else helps to decide.
struct Size: View {
    let bytes: Int64
    var isLit = false
    var note: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(Bytes.text(bytes)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(isLit ? Theme.primary : Theme.tertiary)
            if let note { Text(note).font(.system(size: 11)).foregroundStyle(Theme.tertiary) }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// The icon of something on the disk. With the pointer on its row it becomes the way to it: a
/// click shows it in the Finder.
struct PlaceIcon<Icon: View>: View {
    let isHovered: Bool
    let reveal: () -> Void
    @ViewBuilder let icon: Icon

    var body: some View {
        if isHovered {
            Orb("arrow.up.forward", label: "Show in Finder", size: 28, fill: Theme.control, action: reveal)
        } else {
            icon
        }
    }
}

/// What just went to the Trash, with both ways on from there. It stands above the list, whatever
/// part of that is on screen. On the Clean page the ring says it.
struct OutcomeCard: View {
    let bin: Bin

    var body: some View {
        if let outcome = bin.outcome, !outcome.thrown.isEmpty {
            Card {
                HStack(spacing: 6) {
                    SymbolIcon("trash").padding(.trailing, 5)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("In the Trash").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary)
                        Text(Bytes.text(outcome.trashed)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.tertiary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    TrashButtons(bin: bin)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.top, 10)
        }
    }
}

/// Back out of the Trash, or gone for good.
struct TrashButtons: View {
    let bin: Bin

    var body: some View {
        PillButton("Put back") { bin.putBack() }.help("Everything goes back to where it was")
        PillButton("Free the room") { bin.freeRoom() }.disabled(!bin.canFree).help("Takes it out of the Trash for good. The rest of the Trash stays.")
    }
}
