import ForcequitterKit

/// The energy modes of macOS.
public enum EnergyMode: String, Codable, CaseIterable, Sendable {
    case automatic, low, high
}

/// The mode that is set for each power source. macOS keeps one for the battery and one for the
/// adapter, and whoever changes one leaves the other as it is. A source the Mac does not have is
/// left out.
public typealias EnergyProfile = [PowerSource: EnergyMode]

/// Which energy modes this Mac has and how they are set. Read from what `pmset` lists for the
/// machine at hand: a Mac without High Power Mode simply does not list it.
public struct Energy: Equatable, Sendable {
    /// The power-management switches this Mac lists, of the three that carry the energy mode.
    let switches: Set<String>

    private static let known = ["powermode", "lowpowermode", "highpowermode"]

    init(switches: Set<String>) {
        self.switches = switches
    }

    /// Reads the list of `pmset -g cap`: one switch per line.
    public init(capabilities text: String) {
        let listed = Set(text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        switches = listed.intersection(Self.known)
    }

    public static func probe() -> Energy {
        Energy(capabilities: Tool.run("/usr/bin/pmset", ["-g", "cap"]) ?? "")
    }

    public var hasHigh: Bool { switches.contains("powermode") || switches.contains("highpowermode") }
    public var hasLow: Bool { switches.contains("powermode") || switches.contains("lowpowermode") }

    /// What to hand to `pmset` for a mode on one power source. Nil if this Mac has no such mode.
    func arguments(for mode: EnergyMode, on source: PowerSource) -> [String]? {
        // One switch with three positions on current systems, two separate ones on older ones.
        if switches.contains("powermode") {
            return [source.flag, "powermode", mode == .high ? "2" : mode == .low ? "1" : "0"]
        }
        guard mode != .high || hasHigh, mode != .low || hasLow, !switches.isEmpty else { return nil }
        var arguments = [source.flag]
        if switches.contains("lowpowermode") { arguments += ["lowpowermode", mode == .low ? "1" : "0"] }
        if switches.contains("highpowermode") { arguments += ["highpowermode", mode == .high ? "1" : "0"] }
        return arguments
    }

    /// What is set right now. Any user may read it.
    public static func current() -> EnergyProfile {
        profile(in: Tool.run("/usr/bin/pmset", ["-g", "custom"]) ?? "")
    }

    static func profile(in text: String) -> EnergyProfile {
        PowerSource.settings(in: text).compactMapValues { values in
            if let mode = values["powermode"] { return mode == 2 ? .high : mode == 1 ? .low : .automatic }
            guard values["lowpowermode"] != nil || values["highpowermode"] != nil else { return nil }
            return values["highpowermode"] == 1 ? .high : values["lowpowermode"] == 1 ? .low : .automatic
        }
    }
}

/// What the app may ask of the root helper about energy: one of three modes for a power source.
/// The helper works out the arguments itself, from what this Mac lists.
public enum EnergyCall: HelperCall {
    case set(EnergyProfile)

    public typealias Reply = Bool
    public static let namespace = "energy"

    /// Carries the call out. Runs inside the helper, as root.
    public func perform() -> Bool {
        switch self {
        case .set(let profile):
            let energy = Energy.probe()
            let calls = profile.sorted { $0.key.rawValue < $1.key.rawValue }.map { energy.arguments(for: $0.value, on: $0.key) }
            // All or nothing: a mode this Mac does not have is found out before the first change.
            guard !calls.contains(where: { $0 == nil }) else { return false }
            return calls.allSatisfy { Tool.run("/usr/bin/pmset", $0 ?? []) != nil }
        }
    }
}
