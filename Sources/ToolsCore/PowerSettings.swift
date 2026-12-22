import ForcequitterKit
import Foundation

/// The switches of macOS's power management that decide what may wake a sleeping Mac.
public enum PowerSwitch: String, Codable, CaseIterable, Sendable {
    /// Periodic wakes to fetch mail, sync and back up.
    case powernap
    /// Keeps network connections alive during sleep, e.g. for Find My.
    case tcpkeepalive
    /// Wake when another device asks for the Mac over the network.
    case womp
}

/// Where a power setting applies.
public enum PowerSource: String, Codable, CaseIterable, Sendable {
    case battery, charger

    var flag: String { self == .battery ? "-b" : "-c" }
    private var heading: String { self == .battery ? "Battery Power:" : "AC Power:" }

    /// Reads the output of `pmset -g custom`: a heading per power source, then one setting per
    /// line. What is not a number is left out.
    static func settings(in text: String) -> [PowerSource: [String: Int]] {
        var settings: [PowerSource: [String: Int]] = [:], source: PowerSource?
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let heading = allCases.first(where: { $0.heading == trimmed }) {
                source = heading
                continue
            }
            let fields = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            guard let source, fields.count >= 2, let value = Int(fields[1]) else { continue }
            settings[source, default: [:]][String(fields[0])] = value
        }
        return settings
    }
}

public typealias PowerProfile = [PowerSource: [PowerSwitch: Bool]]

public extension PowerProfile {
    /// Nothing wakes the Mac by itself: every switch it has is off, whatever it runs on.
    var isQuiet: Bool { !isEmpty && values.allSatisfy { !$0.values.contains(true) } }

    /// What was on in either of the two.
    func joined(_ other: PowerProfile) -> PowerProfile { merging(other) { $0.merging($1) { $0 || $1 } } }

    /// The same switches, all of them off.
    var silenced: PowerProfile { mapValues { $0.mapValues { _ in false } } }

    /// The same switches the way a Mac comes: everything on, except that nobody wakes it over the
    /// network while it runs on its battery.
    var factory: PowerProfile {
        reduce(into: [:]) { profile, entry in
            profile[entry.key] = entry.value.reduce(into: [:]) { $0[$1.key] = $1.key != .womp || entry.key == .charger }
        }
    }
}

/// Reads the switches. Any user may read them; changing them takes root.
public enum PowerSettings {
    /// What is set right now, per power source. A switch this Mac does not have is left out.
    public static func current() -> PowerProfile {
        parse(Tool.run("/usr/bin/pmset", ["-g", "custom"]) ?? "")
    }

    static func parse(_ text: String) -> PowerProfile {
        PowerSource.settings(in: text).compactMapValues { values in
            let switches = values.reduce(into: [PowerSwitch: Bool]()) { switches, entry in
                if let key = PowerSwitch(rawValue: entry.key) { switches[key] = entry.value != 0 }
            }
            return switches.isEmpty ? nil : switches
        }
    }
}

/// What the app may ask of the root helper for this module: flipping the switches above, and
/// nothing else of the many things `pmset` can do.
public enum ToolsCall: HelperCall {
    case power(source: PowerSource, switches: [PowerSwitch: Bool])

    public typealias Reply = Bool
    public static let namespace = "tools"

    /// Carries the call out. Runs inside the helper, as root. Only the listed switches and only
    /// 0 or 1 can reach `pmset`, because nothing else can be decoded into this call.
    public func perform() -> Bool {
        switch self {
        case .power(_, let switches):
            return switches.isEmpty || Tool.run("/usr/bin/pmset", arguments) != nil
        }
    }

    /// The arguments `perform` hands to `pmset`.
    var arguments: [String] {
        switch self {
        case .power(let source, let switches):
            [source.flag] + switches.sorted { $0.key.rawValue < $1.key.rawValue }.flatMap { [$0.key.rawValue, $0.value ? "1" : "0"] }
        }
    }
}
