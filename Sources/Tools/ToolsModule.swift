import DesignKit
import ModuleKit
import SwiftUI
import ToolsCore

/// Small things macOS makes hard to reach: keep awake, microphone lock, clean mode, eject all,
/// quiet sleep, appearance.
public enum ToolsModule {
    public static let manifest = ModuleManifest(
        id: "tools", title: "Tools", symbol: "wrench.and.screwdriver",
        summary: "Keep awake, mic lock, eject, quiet sleep"
    ) { ToolsModel(context: $0) }
}

extension ToolsModel: ForcequitterModule {
    public var headline: Headline {
        notice ?? Headline(title: greeting, detail: "What you switch on here ends with one click on its chip.")
    }

    public var isSearchable: Bool { false }

    /// Everything the tools are doing to the Mac right now.
    public var states: [ActiveState] {
        var states: [ActiveState] = []
        if isAwake {
            let title = awakeUntil.map { "Awake until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Awake"
            states.append(ActiveState(id: "tools.awake", symbol: "cup.and.saucer.fill", title: title) { [weak self] in self?.stayAwake(false) })
        }
        if isMicLocked {
            states.append(ActiveState(id: "tools.mic", symbol: "mic.slash.fill", title: "Mic lock") { [weak self] in self?.lockMicrophone(false) })
        }
        if isQuiet {
            states.append(ActiveState(id: "tools.quiet", symbol: "moon.zzz.fill", title: "Quiet sleep") { [weak self] in self?.setQuiet(false) })
        }
        return states
    }

    public func view() -> AnyView {
        AnyView(ToolsView(model: self))
    }

    public var example: String? { "awake 45" }

    public func commands(matching query: String) -> [Command] {
        var commands: [Command] = []
        // "awake 45" or "awake 2h": a time read straight out of what was typed.
        if let minutes = Self.minutes(in: query) {
            let span = minutes % 60 == 0 ? "\(minutes / 60) hour\(minutes == 60 ? "" : "s")" : "\(minutes) minutes"
            commands.append(Command(id: "tools.awake.for", title: "Keep awake for \(span)", icon: .symbol("cup.and.saucer"), isAnswer: true) { [weak self] in
                self?.stayAwake(true, minutes: minutes)
            })
        }
        if isAwake {
            commands.append(Command(id: "tools.awake.off", title: "Let the Mac sleep again", icon: .symbol("cup.and.saucer")) { [weak self] in self?.stayAwake(false) })
        } else {
            commands.append(Command(id: "tools.awake.on", title: "Keep awake", icon: .symbol("cup.and.saucer")) { [weak self] in self?.stayAwake(true) })
            for (title, minutes) in [("Keep awake for 30 minutes", 30), ("Keep awake for 1 hour", 60), ("Keep awake for 2 hours", 120)] {
                commands.append(Command(id: "tools.awake.\(minutes)", title: title, icon: .symbol("cup.and.saucer")) { [weak self] in
                    self?.stayAwake(true, minutes: minutes)
                })
            }
        }
        commands.append(Command(id: "tools.mic", title: isMicLocked ? "Unlock the microphone" : "Lock the microphone", icon: .symbol("mic.slash")) { [weak self] in
            guard let self else { return }
            lockMicrophone(!isMicLocked)
        })
        commands.append(Command(id: "tools.clean", title: "Start clean mode", detail: "Locks keyboard and trackpad", icon: .symbol("keyboard")) { [weak self] in
            self?.startCleaning()
        })
        if !world.volumes().isEmpty {
            commands.append(Command(id: "tools.eject", title: "Eject all volumes", icon: .symbol("eject")) { [weak self] in self?.ejectAll() })
        }
        commands.append(Command(id: "tools.dark", title: world.isDark() ? "Switch to light appearance" : "Switch to dark appearance",
                                icon: .symbol("circle.lefthalf.filled")) { [weak self] in
            guard let self else { return }
            setDark(!world.isDark())
        })
        commands.append(Command(id: "tools.quiet", title: isQuiet ? "End quiet sleep" : "Quiet sleep", detail: "No Power Nap, no network wake",
                                icon: .symbol("moon.zzz")) { [weak self] in
            guard let self else { return }
            setQuiet(!isQuiet)
        })
        return commands
    }

    /// Minutes to stay awake, if the query asks for them: a word "awake" starts with, then a
    /// number, counted in minutes or with an h in hours. At most a day.
    static func minutes(in query: String) -> Int? {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard (2...3).contains(words.count), words[0].count >= 2, "awake".hasPrefix(words[0]) else { return nil }
        var number = words[1], unit = words.count == 3 ? words[2] : ""
        if unit.isEmpty, let last = number.last, last.isLetter {
            unit = String(number.drop { $0.isNumber })
            number = String(number.prefix { $0.isNumber })
        }
        guard let value = Int(number), value > 0 else { return nil }
        let minutes: Int
        switch unit {
        case "", "m", "min", "mins", "minutes": minutes = value
        case "h", "hr", "hour", "hours": minutes = value * 60
        default: return nil
        }
        return minutes <= 1440 ? minutes : nil
    }
}

/// One row per tool.
struct ToolsView: View {
    let model: ToolsModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                row("cup.and.saucer", "Keep awake", awake) { toggle("Keep awake", model.isAwake) { model.stayAwake($0) } }
                if model.isAwake {
                    // How long: unfolded under the switch as a menu.
                    OptionMenu([("For 30 minutes", 30), ("For 1 hour", 60), ("For 2 hours", 120)].map { title, minutes in
                        Option(title, symbol: "timer") { model.stayAwake(true, minutes: minutes) }
                    } + [Option("Without an end", symbol: "infinity") { model.stayAwake(true) }], columns: 2)
                        .padding(.horizontal, 10).padding(.bottom, 8)
                }
                row("display", "Keep the display on too", "For presentations and long reads") {
                    toggle("Keep the display on too", model.keepsDisplay) { model.setKeepsDisplay($0) }
                }
                row("mic.slash", "Mic lock", "Stays muted, whatever unmutes it") {
                    toggle("Mic lock", model.isMicLocked) { model.lockMicrophone($0) }
                }
                row("keyboard", "Clean mode", "Locks keys and trackpad for wiping") {
                    PillButton("Start", action: model.startCleaning)
                }
                row("eject", "Eject all", model.volumes.isEmpty ? "Nothing to eject" : model.volumes.map(\.name).joined(separator: ", ")) {
                    PillButton(model.isEjecting ? "Ejecting" : "Eject", action: model.ejectAll).disabled(model.volumes.isEmpty || model.isEjecting)
                }
                SectionTitle("Sleep")
                row("moon.zzz", "Quiet sleep", "No Power Nap, no network wake") {
                    toggle("Quiet sleep", model.isQuiet) { model.setQuiet($0) }
                }
                row("antenna.radiowaves.left.and.right", "Bluetooth off while asleep",
                    model.world.bluetooth.isAvailable ? "No mouse or keyboard wakes the Mac" : "macOS keeps Bluetooth to itself here") {
                    toggle("Bluetooth off while asleep", model.guardsBluetooth) { model.setGuardsBluetooth($0) }
                        .disabled(!model.world.bluetooth.isAvailable)
                }
                SectionTitle("Look")
                row("circle.lefthalf.filled", "Dark appearance", "Switches macOS between light and dark") {
                    toggle("Dark appearance", model.isDark) { model.setDark($0) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
    }

    private var awake: String {
        guard model.isAwake else { return "The Mac stays on while you are away" }
        return model.awakeUntil.map { "Until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Until you switch it off"
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        ListRow(title: title, detail: detail) { SymbolIcon(symbol) } trailing: { trailing() }
    }

    private func toggle(_ title: String, _ isOn: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { set($0) })).toggleStyle(SwitchStyle())
    }
}
