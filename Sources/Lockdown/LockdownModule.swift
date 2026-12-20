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
        summary: "Lock, mute and clear in one move, or cut every network",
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
        return Headline(title: "For the moment it counts.", detail: "One move locks, mutes and clears. Sealing off cuts every network too.")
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
                ListRow(title: "Lock down", detail: "Lock, mute and clear") { SymbolIcon("lock") } trailing: {
                    PillButton("Now") { model.lock() }
                }
                ListRow(title: "Seal off", detail: model.isSealed ? "In force until you lift it" : "Cuts every network as well",
                        detailTint: model.isSealed ? Theme.accent : Theme.tertiary) { SymbolIcon("lock.shield") } trailing: {
                    PillButton(model.isSealed ? "Lift" : "Now") { model.isSealed ? model.lift() : model.seal() }.disabled(model.isBusy)
                }
                SectionTitle("A lockdown")
                ForEach(LockdownModel.Step.allCases.filter { !$0.isHard }, id: \.self) { step in row(step) }
                SectionTitle("Sealing off also")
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
        return ListRow(title: title, detail: isMissing ? "This macOS does not let Bluetooth be switched" : detail) { SymbolIcon(Self.symbol(step)) } trailing: {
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
