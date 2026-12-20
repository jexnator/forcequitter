import ForcequitterKit

/// The energy modes of macOS.
public enum EnergyMode: String, Codable, CaseIterable, Sendable {
    case automatic, low, high
}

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

    /// What to hand to `pmset` for a mode, for every power source. Nil if this Mac has no such mode.
    func arguments(for mode: EnergyMode) -> [String]? {
        // One switch with three positions on current systems, two separate ones on older ones.
        if switches.contains("powermode") {
            return ["-a", "powermode", mode == .high ? "2" : mode == .low ? "1" : "0"]
        }
        guard mode != .high || hasHigh, mode != .low || hasLow, !switches.isEmpty else { return nil }
        var arguments = ["-a"]
        if switches.contains("lowpowermode") { arguments += ["lowpowermode", mode == .low ? "1" : "0"] }
        if switches.contains("highpowermode") { arguments += ["highpowermode", mode == .high ? "1" : "0"] }
        return arguments
    }

    /// The mode that is set for the power source in use, read from `pmset -g`.
    public static func current() -> EnergyMode {
        mode(in: Tool.run("/usr/bin/pmset", ["-g"]) ?? "")
    }

    static func mode(in text: String) -> EnergyMode {
        var values: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            if fields.count >= 2, known.contains(String(fields[0])), let value = Int(fields[1]) { values[String(fields[0])] = value }
        }
        if let mode = values["powermode"] { return mode == 2 ? .high : mode == 1 ? .low : .automatic }
        if values["highpowermode"] == 1 { return .high }
        return values["lowpowermode"] == 1 ? .low : .automatic
    }
}

/// What the app may ask of the root helper for this module: one of three energy modes. The
/// helper works out the arguments itself, from what this Mac lists.
public enum BoostCall: HelperCall {
    case energy(EnergyMode)

    public typealias Reply = Bool
    public static let namespace = "boost"

    /// Carries the call out. Runs inside the helper, as root.
    public func perform() -> Bool {
        switch self {
        case .energy(let mode):
            guard let arguments = Energy.probe().arguments(for: mode) else { return false }
            return Tool.run("/usr/bin/pmset", arguments) != nil
        }
    }
}
