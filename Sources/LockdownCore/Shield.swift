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
/// The block is one named set of two rules next to the rules macOS keeps itself. Unlike fan
/// speeds the block is not tied to the app staying alive, on purpose. Quitting or killing the
/// app must not be a way to lift a lockdown.
public struct Shield: Sendable {
    public static let anchor = PacketFilter.Anchor.lockdown.name
    /// Local traffic stays, since most apps talk to themselves that way. Everything else is dropped.
    static let rules = "pass quick on lo0 all\nblock drop quick all\n"

    public typealias Runner = PacketFilter.Runner
    public static let system = PacketFilter.system

    private let filter: PacketFilter

    /// - Parameters:
    ///   - base: The rules macOS loads at boot, to which the block is added.
    ///   - directory: Where the reference to the enabled filter is kept until the block is lifted.
    public init(run: @escaping Runner = Shield.system, base: @escaping @Sendable () -> String = { (try? String(contentsOfFile: "/etc/pf.conf", encoding: .utf8)) ?? "" },
                directory: URL = URL(fileURLWithPath: "/var/run")) {
        filter = PacketFilter(.lockdown, run: run, base: base, directory: directory)
    }

    /// Whether the block is in force: its rules are loaded and the filter is running.
    public var isUp: Bool {
        filter.rules.contains("block drop quick all") && filter.isRunning
    }

    public func raise() -> ShieldReport {
        guard filter.load(Self.rules), isUp else {
            lower()
            return ShieldReport(isUp: false, didWork: false)
        }
        return ShieldReport(isUp: true)
    }

    @discardableResult
    public func lower() -> ShieldReport {
        filter.clear()
        let isUp = isUp
        return ShieldReport(isUp: isUp, didWork: !isUp)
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
