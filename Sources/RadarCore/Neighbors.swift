import Darwin
import ForcequitterKit
import Foundation

/// Another device this Mac has exchanged packets with on the local network, as the kernel's
/// neighbour table knows it.
public struct Neighbor: Codable, Equatable, Sendable {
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
    public static func isPrivate(_ mac: String) -> Bool {
        mac.count > 1 && "26ae".contains(mac[mac.index(after: mac.startIndex)])
    }
}

/// Reads the neighbour table. Nothing is sent.
///
/// How much of it the kernel hands out depends on who asks. An app needs the user's yes to
/// "Local Network", and since macOS 27 gets no more than the router even then, with a made-up
/// hardware address. Root sees all of it, which is why the helper reads it as well.
public enum Neighbors {
    /// What stands in place of a hardware address that macOS keeps to itself. An entry with it
    /// is no neighbour anybody could know.
    static let withheld = "02:00:00:00:00:00"

    /// The table as the kernel hands it to this very process, the way `arp` itself reads it.
    public static func table() -> [Neighbor] {
        entries(in: read(AF_INET))
    }

    /// The kernel's answer for one kind of address, unread.
    private static func read(_ family: Int32) -> [UInt8] {
        var name: [Int32] = [CTL_NET, PF_ROUTE, 0, family, NET_RT_FLAGS, RTF_LLINFO]
        var size = 0
        guard sysctl(&name, 6, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // The table can grow between asking for its size and reading it.
        var bytes = [UInt8](repeating: 0, count: size + 4096)
        size = bytes.count
        guard sysctl(&name, 6, &bytes, &size, nil, 0) == 0 else { return [] }
        return Array(bytes.prefix(size))
    }

    /// Walks the kernel's answer: one message per neighbour, each a header followed by the
    /// address and the hardware address. Every length is checked before it is trusted.
    static func entries(in bytes: [UInt8]) -> [Neighbor] {
        let header = MemoryLayout<rt_msghdr>.size
        var neighbors: [Neighbor] = [], offset = 0
        while offset + header <= bytes.count {
            let message = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self) }
            let length = Int(message.rtm_msglen)
            guard length >= header, offset + length <= bytes.count else { break }
            defer { offset += length }
            // The address: its own length first, then family, port and the bytes that count: four
            // for the old kind of address, sixteen for the newer one.
            let address = offset + header
            guard address + 8 <= offset + length else { continue }
            let family = Int32(bytes[address + 1]), addressLength = Int(bytes[address])
            guard family == AF_INET || (family == AF_INET6 && address + 24 <= offset + length) else { continue }
            // Addresses are padded to four bytes.
            let link = address + (addressLength > 0 ? 1 + ((addressLength - 1) | 3) : 4)
            guard link + 8 <= offset + length, bytes[link + 1] == UInt8(AF_LINK) else { continue }
            let nameLength = Int(bytes[link + 5]), hardwareLength = Int(bytes[link + 6]), start = link + 8 + nameLength
            guard hardwareLength == 6, start + 6 <= offset + length else { continue }
            let hardware = bytes[start..<(start + 6)]
            let ip: String
            if family == AF_INET {
                ip = bytes[(address + 4)..<(address + 8)].map(String.init).joined(separator: ".")
                guard isHost(ip) else { continue }
            } else {
                var six = Array(bytes[(address + 8)..<(address + 24)])
                // For an address on the link the kernel notes the interface inside the address
                // itself. That is its own bookkeeping and no part of the address.
                if six[0] == 0xFE, six[1] & 0xC0 == 0x80 { (six[2], six[3]) = (0, 0) }
                var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                guard six[0] != 0xFF, inet_ntop(AF_INET6, six, &text, socklen_t(text.count)) != nil else { continue }
                ip = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
            // Addresses that stand for many devices at once are no device.
            guard let first = hardware.first, first & 1 == 0 else { continue }
            let mac = hardware.map { String(format: "%02x", $0) }.joined(separator: ":")
            var interface = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
            let index = UInt32(bytes[link + 2]) | UInt32(bytes[link + 3]) << 8
            guard mac != withheld, if_indextoname(index, &interface) != nil else { continue }
            neighbors.append(Neighbor(ip: ip, mac: mac, interface: String(decoding: interface.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self),
                                      // Said by the kernel in so many words. That an entry never
                                      // expires does not make it the Mac's own: macOS pins the router's.
                                      isOwn: message.rtm_flags & RTF_LOCAL != 0))
        }
        return neighbors
    }

    /// The addresses in the table nothing has been heard from for about two minutes, although
    /// this Mac asked. The kernel keeps an entry for twenty minutes, so a device that left is in
    /// the table long after; how recently it was heard, only `arp` tells. Empty if it does not.
    public static func quiet() -> Set<String> {
        parseQuiet(Tool.run("/usr/sbin/arp", ["-anl"]) ?? "")
    }

    /// Reads the lines of `arp -anl`, whose fourth column says how long what was heard still
    /// counts: "10.0.0.56  28:24:ff:0:0:9  1m21s  expired  en0  1".
    static func parseQuiet(_ text: String) -> Set<String> {
        var heard = Set<String>(), quiet = Set<String>()
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ").map(String.init)
            guard words.count >= 5, isHost(words[0]) else { continue }
            if words[3] == "expired" { quiet.insert(words[0]) } else { heard.insert(words[0]) }
        }
        // An address can have two entries, as the router's has. One that is alive is enough.
        return quiet.subtracting(heard)
    }

    /// The neighbours by their newer kind of address. A device has such addresses next to its
    /// old one, and can be reached by either. Read from the kernel, and where that says
    /// nothing, from the tool macOS ships for it.
    public static func others() -> [Neighbor] {
        let own = entries(in: read(AF_INET6))
        return own.isEmpty ? parseOthers(Tool.run("/usr/sbin/ndp", ["-an"]) ?? "") : own
    }

    /// Reads the lines of `ndp -an`: "fe80::1%en0  44:df:65:1:2:3  en0 23h59m58s S R".
    static func parseOthers(_ text: String) -> [Neighbor] {
        text.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ").map(String.init)
            guard words.count >= 3, words[0].contains(":") else { return nil }
            // The interface is said twice for an address on the link; once is enough.
            let address = String(words[0].split(separator: "%")[0])
            let parts = words[1].split(separator: ":", omittingEmptySubsequences: false).map { $0.count == 1 ? "0" + $0 : String($0) }
            guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && UInt8($0, radix: 16) != nil }), let first = UInt8(parts[0], radix: 16), first & 1 == 0,
                  Barred(address: address, interface: words[2]).checked != nil else { return nil }
            return Neighbor(ip: address, mac: parts.joined(separator: ":").lowercased(), interface: words[2], isOwn: words.contains("permanent"))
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

    /// Whether an address belongs to another device on this very network.
    func reaches(_ ip: String) -> Bool {
        guard (1...32).contains(prefix), ip != address, let own = Self.number(address), let other = Self.number(ip) else { return false }
        return (own ^ other) >> UInt32(32 - prefix) == 0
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
