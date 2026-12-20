import Darwin
import ForcequitterKit
import Foundation

/// Another device this Mac has exchanged packets with on the local network, as the kernel's
/// neighbour table knows it.
public struct Neighbor: Equatable, Sendable {
    public let ip: String
    /// Hardware address, lower case, two digits per part.
    public let mac: String
    public let interface: String
    /// The entry is this Mac's own address.
    public let isOwn: Bool

    public init(ip: String, mac: String, interface: String, isOwn: Bool = false) {
        self.ip = ip
        self.mac = mac
        self.interface = interface
        self.isOwn = isOwn
    }

    /// Phones, tablets, watches and newer laptops show every network an address they made up
    /// instead of the one their hardware has. Such an address says nothing about who built it.
    public var hasPrivateAddress: Bool {
        mac.count > 1 && "26ae".contains(mac[mac.index(after: mac.startIndex)])
    }
}

/// Reads the neighbour table. Any user may; nothing is sent.
public enum Neighbors {
    public static func current() -> [Neighbor] {
        parse(Tool.run("/usr/sbin/arp", ["-an"]) ?? "")
    }

    /// Reads the lines of `arp -an`: "? (10.0.0.1) at 44:df:65:1:2:3 on en0 ifscope [ethernet]".
    static func parse(_ text: String) -> [Neighbor] {
        text.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ").map(String.init)
            guard words.count >= 6, words[2] == "at", words[4] == "on", words[1].hasPrefix("("), words[1].hasSuffix(")") else { return nil }
            let ip = String(words[1].dropFirst().dropLast())
            let parts = words[3].split(separator: ":", omittingEmptySubsequences: false).map { $0.count == 1 ? "0" + $0 : String($0) }
            guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && UInt8($0, radix: 16) != nil }), isHost(ip) else { return nil }
            let mac = parts.joined(separator: ":").lowercased()
            // Addresses that stand for many devices at once are no device: broadcast and multicast
            // have the lowest bit of the first part set.
            guard let first = UInt8(parts[0], radix: 16), first & 1 == 0 else { return nil }
            return Neighbor(ip: ip, mac: mac, interface: words[5], isOwn: words.contains("permanent"))
        }
    }

    /// A plain IPv4 address of a single host.
    static func isHost(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        return parts.count == 4 && parts[0] != 0 && parts[0] < 224
    }
}

/// How this Mac is attached to its network.
public struct Link: Equatable, Sendable {
    public let interface: String
    public let address: String
    /// Leading bits of the address that name the network.
    public let prefix: Int
    public let gateway: String?

    public init(interface: String, address: String, prefix: Int, gateway: String?) {
        self.interface = interface
        self.address = address
        self.prefix = prefix
        self.gateway = gateway
    }

    /// Every other address of the network, or none if the network is larger than a home or an
    /// office floor: knocking on thousands of doors is not what this is for.
    public var hosts: [String] {
        guard (22...30).contains(prefix), let own = Self.number(address) else { return [] }
        let mask = UInt32.max << UInt32(32 - prefix), network = own & mask, last = network | ~mask
        return (network + 1..<last).filter { $0 != own }.map(Self.text)
    }

    static func number(_ ip: String) -> UInt32? {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        return parts.count == 4 ? parts.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } : nil
    }

    static func text(_ number: UInt32) -> String {
        "\(number >> 24).\(number >> 16 & 0xFF).\(number >> 8 & 0xFF).\(number & 0xFF)"
    }

    /// The link the default route goes over. Nil while the Mac is on no network.
    public static func current() -> Link? {
        let route = Tool.run("/sbin/route", ["-n", "get", "default"]) ?? ""
        guard let interface = field("interface", in: route) else { return nil }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var entry = list
        while let current = entry {
            defer { entry = current.pointee.ifa_next }
            guard String(cString: current.pointee.ifa_name) == interface, let address = current.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let mask = current.pointee.ifa_netmask else { continue }
            let own = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let bits = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            return Link(interface: interface, address: text(own), prefix: bits.nonzeroBitCount, gateway: field("gateway", in: route).flatMap { Neighbors.isHost($0) ? $0 : nil })
        }
        return nil
    }

    /// The value after "name:" in what `route get` prints.
    static func field(_ name: String, in text: String) -> String? {
        text.split(separator: "\n").lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix(name + ":") }
            .map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : $0 }
    }
}
