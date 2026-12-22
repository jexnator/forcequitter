import BatteryCore
import ModuleKit
import SwiftUI

/// The battery: how long it lasts and what draws on it, how it has aged, and a discharge down to
/// a level for one that is always plugged in.
public enum BatteryModule {
    public static let manifest = ModuleManifest(
        id: "battery", title: "Battery", symbol: "battery.25percent",
        summary: "How long it lasts, what draws on it, how it ages",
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
        let level = "\(reading.charge) %", unknown = "macOS is still working out how long."
        switch reading.standing(limit: facts.limit) {
        case .giving:
            // macOS warns at ten percent as well.
            let isLow = reading.charge <= 10
            guard let minutes = reading.minutesLeft else { return Headline(title: "\(level) left.", detail: unknown, isAlert: isLow) }
            return Headline(title: "Lasts until about \(clock(minutes)).", detail: "\(Self.span(minutes)) at this pace.", isAlert: isLow)
        case .charging:
            guard let minutes = reading.minutesLeft else { return Headline(title: "Charging.", detail: unknown) }
            return Headline(title: "Charging until about \(clock(minutes)).", detail: "\(Self.span(minutes)) to go.")
        case .helping:
            return Headline(title: "The adapter is too weak.", detail: "The Mac draws more than it gives. The battery adds the rest.", isAlert: true)
        case .held:
            return Headline(title: "Held at \(level).", detail: "The limit you set in macOS. The adapter powers the Mac.")
        case .sinking:
            return Headline(title: "\(level), above your limit.", detail: "macOS lets it run down to \(facts.limit ?? 0) % by itself.")
        case .full:
            return Headline(title: "Full.", detail: "The adapter powers the Mac.")
        case .resting:
            return Headline(title: "\(level), on the adapter.", detail: "It is not being charged right now.")
        }
    }

    public var isSearchable: Bool { false }

    public var states: [ActiveState] {
        isDraining ? [ActiveState(id: "battery.drain", symbol: "battery.50percent", title: "Down to \(target) %") { [weak self] in self?.stop() }] : []
    }

    public func view() -> AnyView {
        AnyView(BatteryView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        var commands = [Command(id: "battery.settings", title: "Open Battery settings", detail: "Charge limit and health", icon: .symbol("battery.75percent")) { [weak self] in
            self?.openSettings()
        }]
        if canSave {
            commands.append(Command(id: "battery.save", title: isSaving ? "End Low Power Mode" : "Low Power Mode", detail: isSaving ? "Full speed again" : "Lasts longer, runs slower",
                                    icon: .symbol("leaf")) { [weak self] in
                guard let self else { return }
                setSaving(!isSaving)
            })
        }
        if world.canDrain {
            commands.append(isDraining
                ? Command(id: "battery.stop", title: "Back to the power adapter", icon: .symbol("powerplug")) { [weak self] in self?.stop() }
                : Command(id: "battery.drain", title: "Use the battery down to \(target) %", detail: "Although it is plugged in", icon: .symbol("battery.50percent")) { [weak self] in
                    self?.drain()
                })
        }
        return commands
    }

    /// Minutes until a discharge has reached its level, as far as that can be told.
    var timeToTarget: Int? { reading?.minutes(downTo: target) }

    /// The time of day it will be in so many minutes. In steps of five: it is an estimate, and one
    /// that jumps by a minute with every look would only pretend to be more.
    func clock(_ minutes: Int) -> String {
        let time = world.now().addingTimeInterval(Double(minutes) * 60).timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (time / 300).rounded() * 300).formatted(date: .omitted, time: .shortened)
    }

    /// "3 h 10 min", "45 min": in steps of five minutes, and to the minute only for the last ten.
    static func span(_ minutes: Int) -> String {
        let rounded = minutes < 10 ? max(minutes, 1) : Int((Double(minutes) / 5).rounded()) * 5
        let parts = [rounded >= 60 ? "\(rounded / 60) h" : nil, rounded % 60 > 0 ? "\(rounded % 60) min" : nil]
        return parts.compactMap { $0 }.joined(separator: " ")
    }
}
