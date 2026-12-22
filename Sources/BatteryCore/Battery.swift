import ForcequitterKit
import Foundation
import IOKit
import IOKit.ps

/// Where the battery stands. Every field that this Mac or this macOS does not hand out is nil.
public struct BatteryReading: Equatable, Sendable {
    /// Percent.
    public var charge: Int
    public var isCharging: Bool
    /// The Mac draws from its power adapter.
    public var isOnAdapter: Bool
    /// To empty on battery, to full while charging.
    public var minutesLeft: Int?
    public var cycles: Int?
    /// How many cycles it is built for.
    public var ratedCycles: Int?
    /// Watts into the battery (positive) or out of it (negative).
    public var flow: Double?
    /// Watts the Mac draws in total.
    public var load: Double?
    /// Watts the adapter gives right now.
    public var supply: Double?
    /// What the adapter is rated for.
    public var adapterWatts: Int?
    /// Degrees Celsius of the hottest cell.
    public var temperature: Double?
    /// Watt-hours it holds when full, as worn as it is.
    public var capacity: Double?

    public init(charge: Int, isCharging: Bool = false, isOnAdapter: Bool = false, minutesLeft: Int? = nil, cycles: Int? = nil, ratedCycles: Int? = nil,
                flow: Double? = nil, load: Double? = nil, supply: Double? = nil, adapterWatts: Int? = nil, temperature: Double? = nil, capacity: Double? = nil) {
        self.charge = charge
        self.isCharging = isCharging
        self.isOnAdapter = isOnAdapter
        self.minutesLeft = minutesLeft
        self.cycles = cycles
        self.ratedCycles = ratedCycles
        self.flow = flow
        self.load = load
        self.supply = supply
        self.adapterWatts = adapterWatts
        self.temperature = temperature
        self.capacity = capacity
    }

    /// What it does right now.
    /// - Parameter limit: The charge limit set in macOS.
    public func standing(limit: Int?) -> Standing {
        guard isOnAdapter else { return .giving }
        if isCharging { return .charging }
        // An adapter that gives what it can while the battery adds to it does not give enough.
        // One that gives nothing is held off by macOS, which lets the battery sink to its limit.
        if let flow, let supply, flow <= -1, supply >= 5 { return .helping }
        if let limit {
            if charge > limit + 1 { return .sinking }
            if charge >= limit - 1 { return .held }
        }
        return charge >= 99 ? .full : .resting
    }

    /// Minutes until the battery is down to a level if the Mac goes on drawing what it draws now.
    /// Nil if the battery is there already, or does not say how much it holds.
    public func minutes(downTo level: Int) -> Int? {
        guard let capacity, let load, load >= 1, charge > level else { return nil }
        return Int((Double(charge - level) / 100 * capacity / load * 60).rounded())
    }
}

/// What a battery does, by what there is to say about it.
public enum Standing: Sendable {
    /// Powers the Mac on its own.
    case giving
    case charging
    /// Adds to an adapter that is too weak for what the Mac draws.
    case helping
    /// At the limit the user set, where macOS keeps it.
    case held
    /// Above that limit. macOS lets it run down by itself.
    case sinking
    case full
    /// Plugged in and not charging, for a reason macOS does not tell.
    case resting
}

/// What changes rarely and takes a moment to find out.
public struct BatteryFacts: Equatable, Sendable {
    /// The charge limit set in macOS, in percent. Nil if none is set or macOS has none.
    public var limit: Int?
    /// What is left of the capacity the battery had when new, in percent.
    public var health: Int?
    /// macOS's own verdict, e.g. "Good".
    public var condition: String?

    public init(limit: Int? = nil, health: Int? = nil, condition: String? = nil) {
        self.limit = limit
        self.health = health
        self.condition = condition
    }
}

/// Reads the battery. Everything here is open to any user: the power sources macOS publishes,
/// the battery's entry in the registry, and two of macOS's own tools.
public enum Battery {
    /// Nil on a Mac without a battery.
    public static func reading() -> BatteryReading? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let batteries = sources.compactMap { IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any] }
        guard let source = batteries.first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }) else { return nil }
        return reading(source: source, registry: registry())
    }

    /// Whether the Mac runs on its battery right now, which is what the helper checks after it
    /// switched the adapter off.
    public static var isOnBattery: Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        return IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String? == kIOPMBatteryPowerKey
    }

    /// Whether this Mac would fall asleep the moment it runs on its battery: the lid is closed,
    /// and only an adapter keeps it awake like that. Not so if it was told never to sleep.
    public static var isKeptAwakeByAdapter: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        func isSet(_ key: String) -> Bool {
            IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
        }
        return isSet("AppleClamshellState") && !isSet("SleepDisabled")
    }

    static func reading(source: [String: Any], registry: [String: Any]) -> BatteryReading {
        let isCharging = source[kIOPSIsChargingKey] as? Bool ?? false
        let isOnAdapter = source[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        var reading = BatteryReading(charge: source[kIOPSCurrentCapacityKey] as? Int ?? 0, isCharging: isCharging, isOnAdapter: isOnAdapter)
        // macOS says -1 while it is still working the time out, and 0 when there is none to tell.
        let minutes = source[isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1
        if minutes > 0, isCharging || !isOnAdapter { reading.minutesLeft = minutes }
        reading.cycles = registry["CycleCount"] as? Int
        reading.ratedCycles = (registry["DesignCycleCount9C"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        if let volts = registry["Voltage"] as? Int, volts > 0 {
            if let amps = registry["Amperage"] as? Int { reading.flow = Double(volts) * Double(amps) / 1_000_000 }
            // Newer systems keep it one level further down.
            let full = registry["AppleRawMaxCapacity"] ?? (registry["BatteryData"] as? [String: Any])?["AppleRawMaxCapacity"]
            if let full = full as? Int, full > 0 { reading.capacity = Double(volts) * Double(full) / 1_000_000 }
        }
        if let telemetry = registry["PowerTelemetryData"] as? [String: Any] {
            if let load = telemetry["SystemLoad"] as? Int, load > 0 { reading.load = Double(load) / 1000 }
            if isOnAdapter, let supply = telemetry["SystemPowerIn"] as? Int, supply >= 0 { reading.supply = Double(supply) / 1000 }
        }
        if isOnAdapter, let watts = (registry["AdapterDetails"] as? [String: Any])?["Watts"] as? Int, watts > 0 { reading.adapterWatts = watts }
        return reading
    }

    private static func registry() -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == kIOReturnSuccess else { return [:] }
        return properties?.takeRetainedValue() as? [String: Any] ?? [:]
    }

    /// Asks macOS's own tools. Takes around a tenth of a second, so not on the main thread.
    public static func facts() -> BatteryFacts {
        var facts = BatteryFacts(limit: limit(in: Tool.run("/usr/bin/pmset", ["-g", "battlimit"]) ?? ""))
        if let report = Tool.run("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"]) {
            (facts.health, facts.condition) = health(in: Data(report.utf8))
        }
        return facts
    }

    /// The charge limit in what `pmset -g battlimit` prints.
    static func limit(in text: String) -> Int? {
        let values = text.split(separator: "\n").compactMap { line -> Int? in
            let fields = line.split(separator: "=").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ;\t")) }
            return fields.count == 2 && fields[0] == "chargeSocLimitSoc" ? Int(fields[1]) : nil
        }
        // Several entries can stand side by side; the lowest is the one that holds.
        return values.filter { (1..<100).contains($0) }.min()
    }

    /// Capacity and verdict in the system profiler's report.
    static func health(in report: Data) -> (percent: Int?, condition: String?) {
        guard let root = try? JSONSerialization.jsonObject(with: report) as? [String: Any], let items = root["SPPowerDataType"] as? [[String: Any]],
              let health = items.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first else { return (nil, nil) }
        let percent = (health["sppower_battery_health_maximum_capacity"] as? String).flatMap { Int($0.filter(\.isNumber)) }
        return (percent.flatMap { (1...100).contains($0) ? $0 : nil }, health["sppower_battery_health"] as? String)
    }
}
