import DesignKit
import ForcequitterKit
import LockdownCore
import ModuleKit
import SwiftUI

/// One move for the moment the Mac has to be shut tight: lock, mute and clear, or seal it off
/// from every network as well.
public enum LockdownModule {
    public static let manifest = ModuleManifest(
        id: "lockdown", title: "Lockdown", symbol: "lock.shield",
        summary: "Lock, mute and clear in one move",
        reset: {
            // The way back that needs no app: `Forcequitter --reset` lifts a network block.
            _ = try? RootAccess.send(LockdownCall.unblock).get()
            let store = Store<LockdownSettings>(file: Files.home.appending(path: "lockdown.json"))
            if var settings = store.load(), settings.seal != nil {
                settings.seal = nil
                try? store.save(settings)
            }
        }
    ) { LockdownModel(context: $0) }
}

extension LockdownModel: ForcequitterModule {
    public var headline: Headline {
        if let notice { return notice }
        if isSealed { return Headline(title: "This Mac is sealed off.", detail: "Lifting it takes Touch ID or your password.") }
        return Headline(title: "For the moment it counts.", detail: "Each takes one press, also from the palette.")
    }

    public var isSearchable: Bool { false }

    public var states: [ActiveState] {
        isSealed ? [ActiveState(id: "lockdown", symbol: "lock.shield.fill", title: "Sealed off") { [weak self] in self?.lift() }] : []
    }

    public func view() -> AnyView {
        AnyView(LockdownView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        var commands = [Command(id: "lockdown.lock", title: "Lock down now", detail: "Lock, mute, clear", icon: .symbol("lock")) { [weak self] in self?.lock() }]
        commands.append(isSealed
            ? Command(id: "lockdown.lift", title: "Lift the lockdown", icon: .symbol("lock.open")) { [weak self] in self?.lift() }
            : Command(id: "lockdown.seal", title: "Seal this Mac off", detail: "Cuts every network too", icon: .symbol("lock.shield")) { [weak self] in self?.seal() })
        return commands
    }
}

struct LockdownView: View {
    let model: LockdownModel

    private static let titles: [LockdownModel.Step: (String, String)] = [
        .locksScreen: ("Locks the screen", "At once"),
        .mutes: ("Mutes sound and microphone", "On the devices in use"),
        .clearsClipboard: ("Clears the clipboard", "What was copied is gone"),
        .blocksNetwork: ("Blocks every connection", "With the firewall of macOS"),
        .switchesWifiOff: ("Switches Wi-Fi off", "Comes back when lifted"),
        .switchesBluetoothOff: ("Switches Bluetooth off", "Comes back when lifted"),
        .ejects: ("Ejects volumes", "Disks, cards and network shares"),
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                // The two moves are what the module is for: large, side by side, one press each.
                HStack(spacing: 8) {
                    ActionTile(symbol: "lock", title: "Lock down", detail: "Lock, mute and clear", isProminent: true) { model.lock() }
                    ActionTile(symbol: model.isSealed ? "lock.open" : "lock.shield", title: model.isSealed ? "Lift" : "Seal off",
                               detail: model.isSealed ? "In force until you lift it" : "Cuts the network too", isLit: model.isSealed) {
                        model.isSealed ? model.lift() : model.seal()
                    }
                    .disabled(model.isBusy)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
                SectionTitle("Lock down")
                ForEach(LockdownModel.Step.allCases.filter { !$0.isHard }, id: \.self) { step in row(step) }
                SectionTitle("Seal off also")
                ForEach(LockdownModel.Step.allCases.filter(\.isHard), id: \.self) { step in row(step) }
                if !model.apps.isEmpty {
                    SectionTitle("And quits")
                    ForEach(model.apps) { app in
                        ListRow(title: app.name, detail: model.quits(app) ? "Quits, by force if it hangs" : "Stays open") { FileIcon(app.path) } trailing: {
                            Toggle(app.name, isOn: Binding(get: { model.quits(app) }, set: { model.setQuits(app, $0) })).toggleStyle(SwitchStyle())
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
    }

    private func row(_ step: LockdownModel.Step) -> some View {
        let (title, detail) = Self.titles[step] ?? (step.rawValue, "")
        let isMissing = step == .switchesBluetoothOff && !model.world.bluetooth.isAvailable
        return ListRow(title: title, detail: isMissing ? "macOS keeps Bluetooth to itself here" : detail) { SymbolIcon(Self.symbol(step)) } trailing: {
            Toggle(title, isOn: Binding(get: { model.does(step) }, set: { model.set(step, $0) })).toggleStyle(SwitchStyle()).disabled(isMissing)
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
    var isProminent = false
    /// The move is in force.
    var isLit = false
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
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(isLit ? Theme.accent : Theme.tertiary).lineLimit(1)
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
