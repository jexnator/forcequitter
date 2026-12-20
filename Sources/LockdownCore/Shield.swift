import ForcequitterKit
import Foundation

/// Where the network block stands.
public struct ShieldReport: Codable, Equatable, Sendable {
    /// Every connection in and out of this Mac is refused.
    public var isUp: Bool
    /// Whether the last request did what it was asked to.
    public var didWork: Bool

    public init(isUp: Bool, didWork: Bool = true) {
        self.isUp = isUp
        self.didWork = didWork
    }
}

/// Cuts this Mac off from every network with the packet filter that is part of macOS, and takes
/// the cut back. Runs inside the helper, as root.
///
/// The block is one named set of two rules next to the rules macOS keeps itself. Nothing is
/// written to a file the system reads at boot: a restart is always a way out. Unlike fan speeds
/// the block is not tied to the app staying alive, on purpose. Quitting or killing the app must
/// not be a way to lift a lockdown.
public struct Shield: Sendable {
    public static let anchor = Identity.app + ".lockdown"
    /// Local traffic stays, since most apps talk to themselves that way. Everything else is dropped.
    static let rules = "pass quick on lo0 all\nblock drop quick all\n"
    private static let pfctl = "/sbin/pfctl"

    /// Runs a tool with something to read and returns its exit status and everything it printed.
    public typealias Runner = @Sendable (_ tool: String, _ arguments: [String], _ input: String?) -> (status: Int32, output: String)

    private let run: Runner
    private let base: @Sendable () -> String
    private let token: URL

    /// - Parameters:
    ///   - base: The rules macOS loads at boot, to which the block is added.
    ///   - directory: Where the reference to the enabled filter is kept until the block is lifted.
    public init(run: @escaping Runner = Shield.system, base: @escaping @Sendable () -> String = { (try? String(contentsOfFile: "/etc/pf.conf", encoding: .utf8)) ?? "" },
                directory: URL = URL(fileURLWithPath: "/var/run")) {
        self.run = run
        self.base = base
        token = directory.appending(path: "\(Identity.helper).pf-token")
    }

    /// Whether the block is in force: its rules are loaded and the filter is running.
    public var isUp: Bool {
        let rules = run(Self.pfctl, ["-a", Self.anchor, "-s", "rules"], nil)
        let info = run(Self.pfctl, ["-s", "info"], nil)
        return rules.status == 0 && rules.output.contains("block drop quick all") && info.output.contains("Status: Enabled")
    }

    public func raise() -> ShieldReport {
        // The rules go into their own set first, then the set is hooked in, then the filter is
        // switched on. Each step is undone if a later one fails: never half a block.
        guard run(Self.pfctl, ["-a", Self.anchor, "-f", "-"], Self.rules).status == 0,
              run(Self.pfctl, ["-f", "-"], Self.hooked(base())).status == 0 else {
            lower()
            return ShieldReport(isUp: false, didWork: false)
        }
        let enabled = run(Self.pfctl, ["-E"], nil)
        if let reference = Self.token(in: enabled.output) { try? reference.write(to: token, atomically: true, encoding: .utf8) }
        guard isUp else {
            lower()
            return ShieldReport(isUp: false, didWork: false)
        }
        return ShieldReport(isUp: true)
    }

    @discardableResult
    public func lower() -> ShieldReport {
        _ = run(Self.pfctl, ["-a", Self.anchor, "-F", "all"], nil)
        // Back to exactly what macOS loads at boot.
        _ = run(Self.pfctl, ["-f", "/etc/pf.conf"], nil)
        // The filter is only switched off again if it was this block that switched it on.
        if let reference = try? String(contentsOf: token, encoding: .utf8), reference.allSatisfy(\.isNumber), !reference.isEmpty {
            _ = run(Self.pfctl, ["-X", reference], nil)
        }
        try? FileManager.default.removeItem(at: token)
        let isUp = isUp
        return ShieldReport(isUp: isUp, didWork: !isUp)
    }

    /// The system's rules with the block hooked in after the system's own filter rules.
    static func hooked(_ base: String) -> String {
        let hook = "anchor \"\(anchor)\""
        var lines = base.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { $0 != hook }
        // Filter rules have their place: after the last of them, before anything is loaded.
        let place = lines.lastIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("anchor ") }.map { $0 + 1 } ?? lines.count
        lines.insert(hook, at: place)
        return lines.joined(separator: "\n") + "\n"
    }

    /// The reference macOS hands out when the filter is switched on: "Token : 1234567890".
    static func token(in output: String) -> String? {
        output.split(separator: "\n").lazy.compactMap { line -> String? in
            let fields = line.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            return fields.count == 2 && fields[0] == "Token" && !fields[1].isEmpty && fields[1].allSatisfy(\.isNumber) ? fields[1] : nil
        }.first
    }

    /// The real tools.
    public static let system: Runner = { tool, arguments, input in
        let process = Process(), output = Pipe(), source = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        process.standardInput = input == nil ? FileHandle.nullDevice : source
        do { try process.run() } catch { return (-1, "") }
        if let input {
            source.fileHandleForWriting.write(Data(input.utf8))
            try? source.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Switches Wi-Fi off and on with the tool macOS ships for it.
public struct Radio: Sendable {
    private static let tool = "/usr/sbin/networksetup"
    private let run: Shield.Runner

    public init(run: @escaping Shield.Runner = Shield.system) {
        self.run = run
    }

    /// The name of the Wi-Fi device, e.g. "en0". Nil on a Mac without Wi-Fi.
    public var device: String? {
        Self.device(in: run(Self.tool, ["-listallhardwareports"], nil).output)
    }

    /// Finds the device in the list of ports: a "Hardware Port: Wi-Fi" line, then "Device: en0".
    static func device(in ports: String) -> String? {
        let lines = ports.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let port = lines.firstIndex(where: { $0 == "Hardware Port: Wi-Fi" || $0 == "Hardware Port: AirPort" }), lines.indices.contains(port + 1),
              lines[port + 1].hasPrefix("Device: ") else { return nil }
        let name = String(lines[port + 1].dropFirst(8))
        return !name.isEmpty && name.count <= 8 && name.allSatisfy({ $0.isLetter || $0.isNumber }) ? name : nil
    }

    public var isOn: Bool? {
        guard let device else { return nil }
        let answer = run(Self.tool, ["-getairportpower", device], nil)
        return answer.status == 0 ? answer.output.contains(": On") : nil
    }

    public func set(_ isOn: Bool) -> Bool {
        guard let device else { return false }
        return run(Self.tool, ["-setairportpower", device, isOn ? "on" : "off"], nil).status == 0 && self.isOn == isOn
    }
}

/// What the app may ask of the root helper for a lockdown: raise or lower the block, switch
/// Wi-Fi, say how things stand. No rule and no device name crosses the wire.
public enum LockdownCall: HelperCall, Equatable {
    case block
    case unblock
    case wifi(Bool)
    case report

    public struct Reply: Codable, Equatable, Sendable {
        public var shield: ShieldReport
        /// Nil on a Mac without Wi-Fi.
        public var wifi: Bool?

        public init(shield: ShieldReport, wifi: Bool?) {
            self.shield = shield
            self.wifi = wifi
        }
    }

    public static let namespace = "lockdown"

    /// Carries the call out. Runs inside the helper, as root.
    public func perform(shield: Shield = Shield(), radio: Radio = Radio()) -> Reply {
        switch self {
        case .block:
            return Reply(shield: shield.raise(), wifi: radio.isOn)
        case .unblock:
            return Reply(shield: shield.lower(), wifi: radio.isOn)
        case .wifi(let isOn):
            let didWork = radio.set(isOn)
            return Reply(shield: ShieldReport(isUp: shield.isUp, didWork: didWork), wifi: radio.isOn)
        case .report:
            return Reply(shield: ShieldReport(isUp: shield.isUp), wifi: radio.isOn)
        }
    }
}
