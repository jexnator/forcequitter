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
    var heading: String { self == .battery ? "Battery Power:" : "AC Power:" }
}

public typealias PowerProfile = [PowerSource: [PowerSwitch: Bool]]

/// Reads the switches. Any user may read them; changing them takes root.
public enum PowerSettings {
    /// What is set right now, per power source. A switch this Mac does not have is left out.
    public static func current() -> PowerProfile {
        parse(run("/usr/bin/pmset", ["-g", "custom"]) ?? "")
    }

    /// Reads the output of `pmset -g custom`: a heading per power source, then one switch per line.
    static func parse(_ text: String) -> PowerProfile {
        var profile: PowerProfile = [:], source: PowerSource?
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let heading = PowerSource.allCases.first(where: { $0.heading == trimmed }) {
                source = heading
                continue
            }
            let fields = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            guard let source, fields.count >= 2, let key = PowerSwitch(rawValue: String(fields[0])), let value = Int(fields[1]) else { continue }
            profile[source, default: [:]][key] = value != 0
        }
        return profile
    }

    private static func run(_ tool: String, _ arguments: [String]) -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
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
        case .power(let source, let switches):
            guard !switches.isEmpty else { return true }
            let arguments = [source.flag] + switches.sorted { $0.key.rawValue < $1.key.rawValue }.flatMap { [$0.key.rawValue, $0.value ? "1" : "0"] }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
    }

    /// The arguments `perform` hands to `pmset`, for tests.
    var arguments: [String] {
        switch self {
        case .power(let source, let switches):
            [source.flag] + switches.sorted { $0.key.rawValue < $1.key.rawValue }.flatMap { [$0.key.rawValue, $0.value ? "1" : "0"] }
        }
    }
}
