import BatteryCore
import ForcequitterKit
import Foundation
import Hardware
import ModuleKit
import ToolsCore

/// What the module reads on this Mac, next to what `pmset` says, without the panel:
/// `Forcequitter --check-battery`. Changes nothing: the one thing it sets are the energy modes,
/// to what they are already, to see whether the helper gets that far.
@MainActor
public enum BatteryCheck {
    public static func report() -> String {
        guard let reading = Battery.reading() else { return "This Mac has no battery." }
        let facts = Battery.facts()
        return [charge(reading, facts), flow(reading), age(reading, facts), discharge(reading), energy()].joined(separator: "\n")
    }

    private static func charge(_ reading: BatteryReading, _ facts: BatteryFacts) -> String {
        let told = Tool.run("/usr/bin/pmset", ["-g", "batt"])?.split(separator: "\t").last?.split(separator: ";").first ?? "nothing"
        let source = (reading.isOnAdapter ? "on the adapter" : "on the battery") + (reading.isCharging ? ", charging" : "")
        return "Charge \(reading.charge) %, pmset says \(told). Standing: \(reading.standing(limit: facts.limit)), \(source)."
    }

    private static func flow(_ reading: BatteryReading) -> String {
        func watts(_ value: Double?) -> String { value.map { String(format: "%.1f W", $0) } ?? "not told" }
        return "Adapter \(watts(reading.supply)) of \(reading.adapterWatts ?? 0) W, Mac \(watts(reading.load)), battery \(watts(reading.flow))."
    }

    private static func age(_ reading: BatteryReading, _ facts: BatteryFacts) -> String {
        let limit = facts.limit.map { "\($0) %" } ?? "none", health = facts.health.map { "\($0) %" } ?? "not told"
        let capacity = reading.capacity.map { String(format: "%.1f Wh", $0) } ?? "not told"
        let heat = SystemSensors().flatMap { Thermometer(bus: $0).temperatures().battery }.map { String(format: "%.1f °C", $0) } ?? "not told"
        return "Limit \(limit), health \(health) (\(facts.condition ?? "no word")), \(reading.cycles ?? 0) of \(reading.ratedCycles ?? 0) cycles, \(capacity) when full, heat \(heat)."
    }

    private static func discharge(_ reading: BatteryReading) -> String {
        let isOffered = SystemSensors().map(Drain.isOffered) == true, time = reading.minutes(downTo: 60).map(BatteryModel.span) ?? "no time"
        return "A discharge is \(isOffered ? "possible" : "not possible"), to 60 % it would take \(time). Without the adapter this Mac would "
            + (Battery.isKeptAwakeByAdapter ? "fall asleep, with its lid closed." : "stay awake.")
    }

    private static func energy() -> String {
        let energy = Energy.probe(), modes = Energy.current(), isSaving = ProcessInfo.processInfo.isLowPowerModeEnabled
        let listed = modes.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue) \($0.value.rawValue)" }.joined(separator: ", ")
        let result = RootAccess.state != .on ? "root access is off" : (try? RootAccess.send(EnergyCall.set(modes)).get()) == true ? "done" : "failed"
        return "Energy modes: \(listed). Low Power Mode \(energy.hasLow ? "offered" : "not offered") and \(isSaving ? "on" : "off"), "
            + "High Power Mode \(energy.hasHigh ? "offered" : "not offered"). Setting them to what they are: \(result)."
    }
}
