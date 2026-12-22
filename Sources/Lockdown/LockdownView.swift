import DesignKit
import ModuleKit
import SwiftUI

struct LockdownView: View {
    let model: LockdownModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                // The two moves are what the module is for: large, side by side, one press each.
                HStack(spacing: 8) {
                    tile("lock", "Lock down", model.summary.softly, keys: LockdownModel.lockKeys, isProminent: true) { model.lock() }
                    if model.isSealed {
                        tile("lock.open", LockdownModel.liftTitle, model.isBusy ? "One moment" : "Asks who you are", isLit: true) { model.lift() }
                    } else {
                        tile("lock.shield", "Seal off", model.isBusy ? "One moment" : model.summary.hard, keys: LockdownModel.sealKeys) { model.seal() }
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
                SectionTitle("Lock down")
                ForEach(LockdownModel.Step.allCases.filter { !$0.isHard }, id: \.self) { step in row(step) }
                quits
                SectionTitle("Seal off does all that, and also")
                ForEach(LockdownModel.Step.allCases.filter(\.isHard), id: \.self) { step in row(step) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .animation(.easeOut(duration: 0.18), value: model.showsApps)
        }
    }

    private func tile(_ symbol: String, _ title: String, _ detail: String, keys id: String? = nil, isProminent: Bool = false, isLit: Bool = false,
                      action: @escaping () -> Void) -> some View {
        let book = model.context.host.shortcuts
        return ActionTile(symbol: symbol, title: title, detail: detail, isProminent: isProminent, isLit: isLit, action: action)
            .disabled(model.isBusy && !isProminent)
            // The keys lie on the tile and not in it: a button inside a button is never pressed.
            .overlay(alignment: .topTrailing) {
                if let id {
                    KeyRecorder(keys: book.label(id), isWaiting: book.recording == id) { book.record(book.recording == id ? nil : id) } onClear: { book.set(nil, for: id) }
                        .padding(.top, 18).padding(.trailing, 12)
                }
            }
    }

    private func row(_ step: LockdownModel.Step) -> some View {
        let isMissing = step == .switchesBluetoothOff && (!model.world.bluetooth.isAvailable || model.needsBluetooth)
        let inForce = model.isSealed ? standing(of: step) : nil
        return ListRow(title: Self.title(step), detail: inForce ?? detail(step), detailTint: inForce == nil ? Theme.tertiary : Theme.accent) { SymbolIcon(Self.symbol(step)) } trailing: {
            Toggle(Self.title(step), isOn: Binding(get: { model.does(step) }, set: { model.set(step, $0) })).toggleStyle(SwitchStyle())
                // What is in force is lifted as a whole, and not switch by switch.
                .disabled(isMissing || (model.isSealed && step.isHard))
        }
    }

    /// What sealing off has done with this step.
    private func standing(of step: LockdownModel.Step) -> String? {
        guard let seal = model.settings.seal else { return nil }
        switch step {
        case .blocksNetwork: return seal.isBlocked ? "In force" : nil
        case .switchesWifiOff: return seal.wifiWasOn && seal.gaps?.contains(.wifi) != true ? "Off until you lift it" : nil
        case .switchesBluetoothOff: return seal.bluetoothWasOn ? "Off until you lift it" : nil
        case .ejects: return seal.stuck?.isEmpty == false ? "\((seal.stuck ?? []).spoken) stayed connected" : seal.ejected == true ? "Ejected, connect them again later" : nil
        case .locksScreen, .mutes, .clearsClipboard: return nil
        }
    }

    private func detail(_ step: LockdownModel.Step) -> String {
        switch step {
        case .locksScreen: "First, the rest happens behind it"
        case .mutes: "On every device, until you unmute"
        case .clearsClipboard: "Not what a clipboard history holds"
        case .blocksNetwork: model.context.host.root == .on ? "Wired, wireless and VPN" : "Takes root access, which is off"
        case .switchesWifiOff: "Comes back when you lift it"
        case .switchesBluetoothOff:
            !model.world.bluetooth.isAvailable ? "macOS keeps Bluetooth to itself here" : model.needsBluetooth ? "Stays on, your keyboard needs it" : "Comes back when you lift it"
        case .ejects: model.volumes.isEmpty ? "Disks, cards and network shares" : model.volumes.spoken
        }
    }

    // MARK: Apps

    private var quits: some View {
        let chosen = model.apps.filter(model.quits)
        return Group {
            Button { model.showsApps.toggle() } label: {
                ListRow(title: "Quits apps", detail: chosen.isEmpty ? "None chosen" : "\(chosen.map(\.name).spoken), unsaved work is lost",
                        shorter: chosen.isEmpty ? [] : ["\(chosen.count == 1 ? "1 app" : "\(chosen.count) apps"), unsaved work is lost"]) { SymbolIcon("xmark.app") } trailing: {
                    UnfoldMark(isOpen: model.showsApps)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyTarget(.rounded(12), activate: { model.showsApps.toggle() })
            if model.showsApps {
                ForEach(model.apps) { app in
                    ListRow(title: app.name, detail: "") { FileIcon(app.path) } trailing: {
                        Toggle(app.name, isOn: Binding(get: { model.quits(app) }, set: { model.setQuits(app, $0) })).toggleStyle(SwitchStyle())
                    }
                    .padding(.leading, 14)
                }
                if model.apps.isEmpty { EmptyState("No other app is open.") }
            }
        }
    }

    private static func title(_ step: LockdownModel.Step) -> String {
        switch step {
        case .locksScreen: "Locks the screen"
        case .mutes: "Mutes sound and microphones"
        case .clearsClipboard: "Clears the clipboard"
        case .blocksNetwork: "Blocks every connection"
        case .switchesWifiOff: "Switches Wi-Fi off"
        case .switchesBluetoothOff: "Switches Bluetooth off"
        case .ejects: "Ejects volumes"
        }
    }

    private static func symbol(_ step: LockdownModel.Step) -> String {
        switch step {
        case .locksScreen: "lock.display"
        case .mutes: "speaker.slash"
        case .clearsClipboard: "doc.on.clipboard"
        case .blocksNetwork: "network.slash"
        case .switchesWifiOff: "wifi.slash"
        case .switchesBluetoothOff: "antenna.radiowaves.left.and.right.slash"
        case .ejects: "eject"
        }
    }
}

/// One of the two moves: a sign, its name and what it does, the whole tile a button.
private struct ActionTile: View {
    let symbol: String
    let title: String
    let detail: String
    /// The move for the moment it counts: its sign stands out like the one primary button.
    let isProminent: Bool
    /// The move is in force.
    let isLit: Bool
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isProminent ? Theme.onInverse : isLit ? Theme.onSignal : Theme.primary)
                    .frame(width: 36, height: 36)
                    .background(isProminent ? Theme.inverse : isLit ? Theme.signal : Theme.control, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.primary)
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(isLit ? Theme.accent : Theme.tertiary).lineLimit(1).minimumScaleFactor(0.85)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovered ? Theme.highlight : Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(isLit ? Theme.accent : Theme.hairline, lineWidth: isLit ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(isEnabled ? 1 : 0.5)
        }
        .buttonStyle(Pressable())
        .onHover { isHovered = $0 }
        .keyTarget(.rounded(16), activate: action)
        .accessibilityLabel("\(title). \(detail)")
    }
}
