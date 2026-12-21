import BatteryCore
import DesignKit
import ModuleKit
import SwiftUI

/// The battery: how it stands, how it has aged, the charge limit macOS keeps, and a discharge
/// down to a level for a battery that sits full on the adapter.
public enum BatteryModule {
    public static let manifest = ModuleManifest(
        id: "battery", title: "Battery", symbol: "battery.25percent",
        summary: "Charge, health, heat and a discharge",
        probe: { Battery.reading() == nil ? .unavailable("This Mac has no battery.") : .ready }
    ) { BatteryModel(context: $0) }
}

extension BatteryModel: ForcequitterModule {
    public var headline: Headline {
        if let notice { return notice }
        guard let reading else { return Headline(title: "One moment.", detail: "Asking the battery.") }
        if isDraining {
            return Headline(title: "Running on the battery.", detail: "Down to \(target) %, then the adapter comes back.")
        }
        if reading.isCharging {
            return Headline(title: "Charging, \(reading.charge) %.", detail: reading.minutesLeft.map { "Full in \(Self.time($0))." } ?? "macOS is still working out how long.")
        }
        if reading.isOnAdapter {
            if let limit = facts.limit, abs(reading.charge - limit) <= 1 {
                return Headline(title: "Holding at \(reading.charge) %.", detail: "macOS keeps the limit of \(limit) % you set.")
            }
            if let limit = facts.limit, reading.charge > limit {
                return Headline(title: "\(reading.charge) %, above your limit.", detail: "macOS lets it run down to \(limit) % by itself.")
            }
            return Headline(title: "\(reading.charge) %, on the adapter.", detail: reading.charge >= 99 ? "The battery is full." : "The battery is not being charged.")
        }
        return Headline(title: "\(reading.charge) % left.", detail: reading.minutesLeft.map { "About \(Self.time($0)) at this pace." } ?? "macOS is still working out how long.")
    }

    public var isSearchable: Bool { false }

    public var states: [ActiveState] {
        isDraining ? [ActiveState(id: "battery.drain", symbol: "battery.50percent", title: "Down to \(target) %") { [weak self] in self?.stop() }] : []
    }

    public func view() -> AnyView {
        AnyView(BatteryView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        var commands = [Command(id: "battery.settings", title: "Open Battery settings", detail: "Charge limit and Low Power Mode", icon: .symbol("battery.75percent")) { [weak self] in
            self?.openSettings()
        }]
        if world.canDrain {
            commands.append(isDraining
                ? Command(id: "battery.stop", title: "Back to the power adapter", icon: .symbol("powerplug")) { [weak self] in self?.stop() }
                : Command(id: "battery.drain", title: "Use the battery down to \(target) %", detail: "Even while plugged in", icon: .symbol("battery.50percent")) { [weak self] in
                    self?.drain()
                })
        }
        return commands
    }

    /// Hours and minutes the way a clock shows them.
    static func time(_ minutes: Int) -> String {
        "\(minutes / 60):" + String(format: "%02d", minutes % 60)
    }
}

struct BatteryView: View {
    let model: BatteryModel

    var body: some View {
        if let reading = model.reading {
            ScrollView {
                VStack(spacing: 8) {
                    Readout(title: "Charge", value: "\(reading.charge) %") {
                        Meter(Double(reading.charge) / 100)
                        caption(source(reading))
                    }
                    HStack(spacing: 8) {
                        Readout(title: "Health", value: model.facts.health.map { "\($0) %" } ?? "–") { caption(health(reading)) }
                        Readout(title: "Heat", value: reading.temperature.map { "\(Int($0.rounded())) °C" } ?? "–") {
                            caption(reading.temperature == nil ? "This Mac does not say" : "Hottest cell")
                        }
                    }
                    Readout(title: "Power", value: reading.load.map { String(format: "%.1f W", $0) } ?? "–") { caption(power(reading)) }
                    Card {
                        ListRow(title: "Charge limit", detail: model.facts.limit.map { "macOS holds \($0) %" } ?? "Set in macOS, not here") {
                            SymbolIcon("gauge.with.needle")
                        } trailing: {
                            PillButton("Settings") { model.openSettings() }
                        }
                        .padding(-6)
                    }
                    if model.world.canDrain {
                        Card {
                            VStack(spacing: 8) {
                                Fader(symbol: "battery.50percent", title: "Use the battery down to", text: "\(model.target) %",
                                      value: Binding(get: { model.targetShare }, set: { model.targetShare = $0 })) { model.setTarget() }
                                HStack {
                                    caption(model.isDraining ? "The adapter is ignored until then" : "Even while plugged in. Never below 20 %.")
                                    Spacer()
                                    PillButton(model.isDraining ? "Stop" : "Start") { model.isDraining ? model.stop() : model.drain() }
                                        .disabled(model.isBusy)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        } else {
            EmptyState("Asking the battery.")
        }
    }

    private func source(_ reading: BatteryReading) -> String {
        if model.isDraining { return "On the battery, adapter ignored" }
        if reading.isCharging { return "Charging" + (reading.adapterWatts.map { " from a \($0) W adapter" } ?? "") }
        if reading.isOnAdapter { return "On the adapter, not charging" }
        return "On the battery"
    }

    private func health(_ reading: BatteryReading) -> String {
        let parts = [reading.cycles.map { "\($0) cycles" }, model.facts.condition].compactMap { $0 }
        return parts.isEmpty ? "macOS does not say" : parts.joined(separator: " · ")
    }

    private func power(_ reading: BatteryReading) -> String {
        var parts = ["What the Mac draws right now"]
        // Taken from the battery, the flow is the figure above: said in words, not twice in numbers.
        if let flow = reading.flow, abs(flow) >= 0.1 { parts = [flow > 0 ? String(format: "%.1f W into the battery", flow) : "All of it from the battery"] }
        if let watts = reading.adapterWatts { parts.append("\(watts) W adapter") }
        return parts.joined(separator: " · ")
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
    }
}
