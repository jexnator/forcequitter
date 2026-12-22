import DesignKit
import ModuleKit
import SwiftUI
import ToolsCore

/// Keeping awake on top, since it is the one that comes with a question: for how long? Below it
/// one row for each of the other tools.
struct ToolsView: View {
    let model: ToolsModel

    /// How long, as the choice under the switch.
    private enum Length: Hashable {
        case minutes(Int), forever, companion
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                awake.padding(.horizontal, 4).padding(.bottom, 6)
                row(ToolsModel.presentSymbol, "Present", "Covers the desktop, display stays on") {
                    toggle("Present", model.isPresenting) { model.present($0) }
                }
                row("keyboard", "Clean mode", "Black screen, keys and trackpad locked") {
                    PillButton("Start", action: model.startCleaning)
                }
                row("eject", "Eject all", model.volumes.isEmpty ? "Nothing is connected" : model.volumes.map(\.name).spoken) {
                    if !model.volumes.isEmpty { PillButton(model.isEjecting ? "Ejecting" : "Eject", action: model.ejectAll).disabled(model.isEjecting) }
                }
                row("circle.lefthalf.filled", "Dark appearance", "Switches macOS between light and dark") {
                    toggle("Dark appearance", model.isDark) { model.setDark($0) }
                }
                SectionTitle("While it sleeps")
                row("moon.zzz", "Quiet sleep", "No background wakes, no Find My") {
                    toggle("Quiet sleep", model.isQuiet) { model.setQuiet($0) }
                }
                // What the switch is good for comes first; that macOS asks once is seen on flipping it.
                row("antenna.radiowaves.left.and.right.slash", "Bluetooth off",
                    model.bluetoothHurdle.flatMap { $0 == .unasked ? nil : $0.text } ?? "No mouse or keyboard wakes it") {
                    toggle("Bluetooth off", model.guardsBluetooth) { model.setGuardsBluetooth($0) }
                        .disabled(model.bluetoothHurdle == .missing)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .animation(.easeOut(duration: 0.18), value: model.companions == nil)
        }
    }

    // MARK: Keep awake

    private var awake: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                row("cup.and.saucer", "Keep awake", detail) {
                    toggle("Keep awake", model.isAwake) { $0 ? model.stayAwake() : model.letSleep() }
                }
                Choice([(Length?.some(.minutes(30)), "30 min"), (.minutes(60), "1 h"), (.minutes(120), "2 h"), (.forever, "No end"), (.companion, "While an app runs")],
                       selection: length) { choose($0) }
                    .frame(maxWidth: .infinity)
                if let companions = model.companions { list(companions) }
                row("display", "Display too", "Otherwise it goes dark as usual") {
                    toggle("Display too", model.keepsDisplay) { model.setKeepsDisplay($0) }
                }
            }
        }
    }

    private var length: Length? {
        if model.companions != nil { return .companion }
        return switch model.span {
        case .minutes(let minutes, _): .minutes(minutes)
        case .forever: .forever
        case .companion: .companion
        case nil: nil
        }
    }

    private func choose(_ length: Length?) {
        switch length {
        case .minutes(let minutes): model.stayAwake(minutes: minutes)
        case .forever: model.stayAwake()
        case .companion: model.toggleCompanions()
        case nil: break
        }
    }

    /// Until when. Beforehand what no app can change: a closed lid sends the Mac to sleep.
    private var detail: String {
        switch model.span {
        case nil: model.world.hasLid ? "Stays on as long as the lid is open" : "Stays on while you are away"
        case .forever: "Until you switch it off"
        case .minutes(_, let end): "Until \(ToolsModel.clock(end))"
        case .companion(let companion): "Until \(companion.end)"
        }
    }

    /// Commands one below the other with the place they run in, apps in two columns.
    private func list(_ companions: [Companion]) -> some View {
        let commands = companions.filter { !$0.isApp }, apps = companions.filter(\.isApp), now = model.world.now()
        return VStack(spacing: 6) {
            if !commands.isEmpty {
                OptionMenu(commands.map { command in
                    Option(command.name, symbol: "terminal", id: "\(command.id)", note: command.note(at: now)) { model.stayAwake(with: command) }
                })
            }
            if !apps.isEmpty {
                OptionMenu(apps.map { app in Option(app.name, file: app.path, id: "\(app.id)") { model.stayAwake(with: app) } }, columns: 2)
            }
            if companions.isEmpty { EmptyState("No other app is open.") }
        }
    }

    // MARK: Parts

    private func row(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        ListRow(title: title, detail: detail) { SymbolIcon(symbol) } trailing: { trailing() }
    }

    private func toggle(_ title: String, _ isOn: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { set($0) })).toggleStyle(SwitchStyle())
    }
}
