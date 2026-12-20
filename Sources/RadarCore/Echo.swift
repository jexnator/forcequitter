import Darwin
import Foundation

/// Asks devices whether they are there and measures how long the answer takes: what `ping`
/// does, for many devices at once and without a helper tool. macOS lets any program send this
/// one kind of question without special rights.
public enum Echo {
    /// How long each device took to answer, in seconds, by address. A device that is missing
    /// did not answer in time, which is what phones and well-shut computers do on purpose.
    /// - Parameter rounds: How often each device is asked; the quickest answer counts, since
    ///   everything that delays an answer only ever makes it slower.
    public static func times(to addresses: [String], rounds: Int = 2, waiting seconds: TimeInterval = 0.6) -> [String: TimeInterval] {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard socket >= 0, !addresses.isEmpty else { return [:] }
        defer { close(socket) }
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        let targets = addresses.prefix(1024).compactMap { text -> (text: String, address: sockaddr_in)? in
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            return inet_pton(AF_INET, text, &address.sin_addr) == 1 ? (text, address) : nil
        }
        let identifier = UInt16(truncatingIfNeeded: getpid())
        var best: [String: TimeInterval] = [:]
        for round in 0..<max(rounds, 1) {
            var sentAt: [UInt32: (text: String, at: UInt64)] = [:]
            for (index, target) in targets.enumerated() {
                var address = target.address
                let packet = question(identifier: identifier, sequence: UInt16(truncatingIfNeeded: round * targets.count + index))
                let sent = packet.withUnsafeBytes { bytes in
                    withUnsafePointer(to: &address) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(socket, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                    }
                }
                if sent == packet.count { sentAt[target.address.sin_addr.s_addr] = (target.text, clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) }
            }
            collect(from: socket, asked: sentAt, until: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + UInt64(seconds * 1_000_000_000), into: &best)
        }
        return best
    }

    /// Asks one device several times in a row, a beat apart, and hands over each answer as it
    /// comes: nil for a question that stayed unanswered. Blocks for as long as it takes.
    public static func series(to address: String, count: Int = 5, every seconds: TimeInterval = 0.3, report: (TimeInterval?) -> Void) {
        for round in 0..<max(count, 1) {
            let started = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
            report(times(to: [address], rounds: 1, waiting: 0.8)[address])
            guard round < count - 1 else { break }
            // The rest of the beat is waited out, so that the questions keep their distance.
            let spent = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - started) / 1_000_000_000
            if spent < seconds { _ = poll(nil, 0, Int32((seconds - spent) * 1000)) }
        }
    }

    /// One question: type 8, no code, a checksum, who asks and which question it is, and a few
    /// bytes to carry.
    static func question(identifier: UInt16, sequence: UInt16) -> [UInt8] {
        var packet: [UInt8] = [8, 0, 0, 0, UInt8(identifier >> 8), UInt8(identifier & 0xFF), UInt8(sequence >> 8), UInt8(sequence & 0xFF)]
        packet += Array("forcequitter".utf8)
        let sum = checksum(packet)
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(sum & 0xFF)
        return packet
    }

    /// The checksum every such packet carries: the complement of the sum of its 16-bit words.
    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for index in stride(from: 0, to: bytes.count, by: 2) {
            sum += UInt32(bytes[index]) << 8 | (index + 1 < bytes.count ? UInt32(bytes[index + 1]) : 0)
        }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(truncatingIfNeeded: sum)
    }

    /// Whether a packet that came in is an answer to such a question. macOS hands it over with
    /// the header of the network layer in front, whose first half byte says how long that header
    /// is; a system that leaves the header off is understood as well.
    static func isAnswer(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard let first = bytes.first else { return false }
        let header = first >> 4 == 4 ? Int(first & 0x0F) * 4 : 0
        return bytes.count >= header + 8 && bytes[bytes.startIndex + header] == 0 && bytes[bytes.startIndex + header + 1] == 0
    }

    private static func collect(from socket: Int32, asked: [UInt32: (text: String, at: UInt64)], until deadline: UInt64, into best: inout [String: TimeInterval]) {
        var open = asked
        var buffer = [UInt8](repeating: 0, count: 1500)
        while !open.isEmpty {
            let now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
            guard now < deadline else { return }
            var entry = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
            guard poll(&entry, 1, Int32(min((deadline - now) / 1_000_000 + 1, 1000))) > 0 else { continue }
            var from = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(socket, &buffer, buffer.count, 0, $0, &length) }
            }
            let arrived = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
            guard count > 0, isAnswer(buffer[0..<count]), let asked = open.removeValue(forKey: from.sin_addr.s_addr), arrived >= asked.at else { continue }
            let seconds = Double(arrived - asked.at) / 1_000_000_000
            best[asked.text] = min(best[asked.text] ?? seconds, seconds)
        }
    }
}
