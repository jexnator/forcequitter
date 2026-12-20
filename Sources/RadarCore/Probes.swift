import Darwin
import Foundation
import Network

/// Makes the network show itself. Nothing here logs in anywhere or opens a connection: a device
/// only has to answer the question every network asks all the time, "who has this address?".
public enum Probes {
    /// Sends one tiny datagram to every address. The packet itself goes nowhere useful (the
    /// discard port); what matters is that the Mac has to look up each address to send it, and
    /// every device that is there answers that lookup.
    public static func knock(on hosts: [String]) {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { return }
        defer { close(socket) }
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        for host in hosts.prefix(1024) {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = UInt16(9).bigEndian
            guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { continue }
            var byte: UInt8 = 0
            withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = sendto(socket, &byte, 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
    }

    /// Whether the local network is open to this app: whether the user said yes to "Local Network".
    /// A connection to the router either gets an answer, open or refused, or it is turned away
    /// before it leaves the Mac. Only the second means no.
    public static func isLocalNetworkOpen(via address: String) -> Bool {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return false }
        defer { close(socket) }
        var router = sockaddr_in()
        router.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        router.sin_family = sa_family_t(AF_INET)
        router.sin_port = UInt16(80).bigEndian
        guard inet_pton(AF_INET, address, &router.sin_addr) == 1 else { return false }
        var timeout = timeval(tv_sec: 1, tv_usec: 500_000)
        setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let result = withUnsafePointer(to: &router) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        // A router that does not answer on that port is still a router that was reached.
        return result == 0 || ![EHOSTUNREACH, ENETUNREACH, EPERM, EACCES, EHOSTDOWN].contains(errno)
    }

    /// Makes macOS ask the user whether this app may use the local network. The question only
    /// comes up for a connection made through the system's own networking layer, and only until
    /// it has been answered once; after that this does nothing but send one byte to the router's
    /// discard port.
    public static func ask(_ address: String) {
        guard Neighbors.isHost(address), let port = NWEndpoint.Port(rawValue: 9) else { return }
        let connection = NWConnection(host: NWEndpoint.Host(address), port: port, using: .udp)
        let queue = DispatchQueue(label: "radar.ask")
        connection.stateUpdateHandler = { state in
            if case .ready = state { connection.send(content: Data([0]), completion: .contentProcessed { _ in }) }
        }
        connection.start(queue: queue)
        // Long enough for the question to come up; the connection itself is of no use.
        queue.asyncAfter(deadline: .now() + 3) { connection.cancel() }
    }

    /// Asks the devices that announce themselves (TVs, speakers, routers, storage) who they are,
    /// the way every media player on the network does. Returns what each one calls itself, by address.
    public static func announcements(waiting seconds: TimeInterval = 1.5) -> [String: String] {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { return [:] }
        defer { close(socket) }
        var timeout = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var group = sockaddr_in()
        group.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        group.sin_family = sa_family_t(AF_INET)
        group.sin_port = UInt16(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &group.sin_addr)
        let question = Array("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: ssdp:all\r\n\r\n".utf8)
        let sent = withUnsafePointer(to: &group) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(socket, question, question.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard sent > 0 else { return [:] }

        var found: [String: String] = [:], buffer = [UInt8](repeating: 0, count: 2048)
        let deadline = Date().addingTimeInterval(seconds)
        // Bounded in time and in number: an answer is text from a stranger, and so is their count.
        while Date() < deadline, found.count < 256 {
            var sender = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(socket, &buffer, buffer.count, 0, $0, &length) }
            }
            guard count > 0 else { continue }
            var name = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &sender.sin_addr, &name, socklen_t(INET_ADDRSTRLEN)) != nil,
                  let server = server(in: String(decoding: buffer.prefix(count), as: UTF8.self)) else { continue }
            found[text(name)] = server
        }
        return found
    }

    /// The text in a buffer a C function filled, up to its end mark.
    private static func text(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// What a device calls itself in its answer: the "SERVER" line, reduced to plain characters.
    static func server(in answer: String) -> String? {
        let line = answer.split(whereSeparator: \.isNewline).first { $0.lowercased().hasPrefix("server:") }
        guard let value = line?.dropFirst(7) else { return nil }
        let plain = String(value.unicodeScalars.filter { $0.isASCII && $0.value >= 32 && $0.value < 127 }.map(Character.init))
            .trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? nil : String(plain.prefix(120))
    }

    /// The names devices go by, asked of the system's resolver for all of them at once. A device
    /// that does not answer costs nothing but the wait, which is bounded.
    public static func names(of addresses: [String], waiting seconds: TimeInterval = 2) -> [String: String] {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var names: [String: String] = [:]
        }
        let box = Box(), group = DispatchGroup()
        for address in addresses.prefix(128) {
            DispatchQueue.global(qos: .utility).async(group: group) {
                var socket = sockaddr_in()
                socket.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                socket.sin_family = sa_family_t(AF_INET)
                guard inet_pton(AF_INET, address, &socket.sin_addr) == 1 else { return }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = withUnsafePointer(to: &socket) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
                    }
                }
                guard result == 0, let name = tidy(text(host)) else { return }
                box.lock.withLock { box.names[address] = name }
            }
        }
        _ = group.wait(timeout: .now() + seconds)
        return box.lock.withLock { box.names }
    }

    /// A host name as a person would say it: without the network's suffix, and only if it is one.
    static func tidy(_ host: String) -> String? {
        var name = host.hasSuffix(".") ? String(host.dropLast()) : host
        for suffix in [".local", ".lan", ".home", ".fritz.box", ".localdomain", ".internal"] where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        let isPlain = name.unicodeScalars.allSatisfy { $0.properties.isAlphabetic || $0.properties.numericType != nil || "-_. ".unicodeScalars.contains($0) }
        return name.isEmpty || name.count > 63 || !isPlain || Neighbors.isHost(name) ? nil : name
    }
}
