import Darwin
import ForcequitterKit
import Foundation

/// One address of a device that is shut out, on the interface it is reached through.
public struct Barred: Codable, Equatable, Hashable, Sendable {
    public let address: String
    public let interface: String

    public init(address: String, interface: String) {
        self.address = address
        self.interface = interface
    }

    /// The address as this Mac writes it, and which kind it is. Nil unless it is one single
    /// address of a device and the interface looks like one: what is not checked never reaches
    /// the filter. The text that goes on is made here, from the number, not taken from the caller.
    var checked: (address: String, family: String, interface: String)? {
        guard (2...15).contains(interface.count), let digits = interface.firstIndex(where: \.isNumber), digits != interface.startIndex,
              interface[..<digits].allSatisfy({ $0.isASCII && $0.isLowercase }), interface[digits...].allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        // An address on the link may carry the interface it belongs to; it has to be this one.
        let parts = address.split(separator: "%", omittingEmptySubsequences: false)
        guard parts.count == 1 || (parts.count == 2 && parts[1] == interface), let text = parts.first.map(String.init) else { return nil }
        var four = in_addr(), six = in6_addr()
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if inet_pton(AF_INET, text, &four) == 1 {
            // Not the whole network, not a group, not this Mac talking to itself.
            let first = UInt8(truncatingIfNeeded: UInt32(bigEndian: four.s_addr) >> 24)
            guard first != 0, first != 127, first < 224, inet_ntop(AF_INET, &four, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            return (Self.text(buffer), "inet", interface)
        }
        if inet_pton(AF_INET6, text, &six) == 1 {
            let first = withUnsafeBytes(of: &six) { $0[0] }
            let isSet = withUnsafeBytes(of: &six) { $0.dropLast().contains { $0 != 0 } }
            guard first != 0xFF, isSet, inet_ntop(AF_INET6, &six, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            return (Self.text(buffer), "inet6", interface)
        }
        return nil
    }

    private static func text(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// Shuts single devices out of this Mac with the packet filter that is part of macOS. Runs
/// inside the helper, as root.
///
/// A device that is shut out can start nothing with this Mac: no ping, no connection, no
/// announcement gets in. This Mac can still reach the device, and what the device answers to
/// that comes back. The fence stands around this Mac only. On the network itself the device
/// goes on as before; only the router can change that.
public struct Fence: Sendable {
    /// More than this is no longer a handful of devices somebody picked.
    public static let limit = 64

    private let filter: PacketFilter

    public init(filter: PacketFilter = PacketFilter(.radar, yieldsToOthers: true)) {
        self.filter = filter
    }

    /// The rules for a set of addresses. Nil if one of them is not what it has to be.
    static func rules(for barred: [Barred]) -> String? {
        guard !barred.isEmpty, barred.count <= limit else { return nil }
        var lines: [String] = []
        for entry in barred {
            guard let checked = entry.checked else { return nil }
            // What this Mac starts gets out, and the answers to it are let back in. Everything
            // else that comes from the device is dropped without a word.
            lines.append("pass out quick on \(checked.interface) \(checked.family) from any to \(checked.address) keep state")
            lines.append("block drop in quick on \(checked.interface) \(checked.family) from \(checked.address) to any")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public var isUp: Bool {
        filter.rules.contains("block drop in quick") && filter.isInForce
    }

    /// Stands the fence around exactly these addresses. None takes it down.
    public func raise(_ barred: [Barred]) -> Bool {
        guard !barred.isEmpty else {
            lower()
            return true
        }
        guard let rules = Self.rules(for: barred), filter.load(rules), isUp else {
            lower()
            return false
        }
        return true
    }

    public func lower() {
        filter.clear()
    }

    /// Whether the filter of macOS runs at all, for this fence or for anybody else.
    public var filterRuns: Bool { filter.isRunning }
}

/// What the helper answers for Radar.
public struct RadarReply: Codable, Equatable, Sendable {
    /// The neighbour table, for a look.
    public var neighbors: [Neighbor]
    /// The same for the newer kind of address, which a device has as well.
    public var others: [Neighbor]
    /// The addresses in the table that have fallen silent. Only for a look.
    public var quiet: [String]
    /// Whether devices are shut out right now.
    public var isFenced: Bool
    /// Whether the last request did what it was asked to.
    public var didWork: Bool
    /// Whether the packet filter of macOS runs at all after the request, for the fence or for
    /// anything else. Nil where it was not looked at.
    public var filterRuns: Bool?

    public init(neighbors: [Neighbor] = [], others: [Neighbor] = [], quiet: [String] = [], isFenced: Bool = false, didWork: Bool = true, filterRuns: Bool? = nil) {
        self.neighbors = neighbors
        self.others = others
        self.quiet = quiet
        self.isFenced = isFenced
        self.didWork = didWork
        self.filterRuns = filterRuns
    }
}

/// What the app may ask of the root helper for Radar: the neighbour table, and a fence around
/// devices the user picked. The app only asks for the table once the user has opened the local
/// network to it.
public enum RadarCall: HelperCall, Equatable {
    /// The table, by both kinds of address: where the devices are that are shut out.
    case neighbors
    /// The table as a look needs it: who is in it, and who has fallen silent.
    case look
    /// Shut exactly these addresses out of this Mac. None lifts the fence.
    case fence([Barred])

    public typealias Reply = RadarReply
    public static let namespace = "radar"
}

/// Helper side of Radar: carries out the calls and keeps the fence for as long as the app that
/// asked for it stays connected.
public final class FenceKeeper: @unchecked Sendable {
    private let fence: Fence
    private let lease: Lease
    private let neighbors: @Sendable () -> (four: [Neighbor], six: [Neighbor])
    private let quiet: @Sendable () -> Set<String>

    /// - Parameters:
    ///   - queue: The helper's serial queue.
    ///   - neighbors: Reads the two neighbour tables.
    ///   - quiet: Reads which addresses have fallen silent.
    public init(fence: Fence = Fence(), queue: DispatchQueue, directory: URL = URL(fileURLWithPath: "/var/run"),
                neighbors: @escaping @Sendable () -> (four: [Neighbor], six: [Neighbor]) = { (Neighbors.table(), Neighbors.others()) },
                quiet: @escaping @Sendable () -> Set<String> = { Neighbors.quiet() }) {
        self.fence = fence
        self.neighbors = neighbors
        self.quiet = quiet
        // Nothing has to be looked after while the fence stands; the lease is what takes it
        // down when the app lets go, quits or crashes.
        lease = Lease("fence", queue: queue, every: 60, directory: directory) { true } release: { fence.lower() }
    }

    /// At helper start: a helper that died while the fence stood left it standing. Down it comes.
    public func recover() {
        lease.recover { fence.lower() }
    }

    /// Answers one call. Nil refuses it.
    public func answer(_ call: RadarCall, from peer: Peer) -> RadarReply? {
        switch call {
        case .neighbors:
            let tables = neighbors()
            return RadarReply(neighbors: Array(tables.four.prefix(2048)), others: Array(tables.six.prefix(2048)), isFenced: lease.isHeld)
        case .look:
            return RadarReply(neighbors: Array(neighbors().four.prefix(2048)), quiet: Array(quiet().prefix(2048)), isFenced: lease.isHeld)
        case .fence(let barred):
            guard barred.count <= Fence.limit else { return nil }
            let didWork = fence.raise(barred)
            if didWork, !barred.isEmpty { lease.begin(for: peer) } else { lease.end() }
            return RadarReply(isFenced: lease.isHeld, didWork: didWork, filterRuns: fence.filterRuns)
        }
    }
}
