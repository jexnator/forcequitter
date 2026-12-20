import Darwin
import Foundation

/// Something a device offers to the network, told by the door it keeps open for it.
public struct Service: Equatable, Hashable, Sendable {
    public let port: UInt16
    /// What it is, in words anybody understands.
    public let title: String
    /// How to open it from here, if it can be opened: "http", "https", "smb", "vnc", "ssh".
    public let scheme: String?

    /// The doors worth knocking on: a handful that tell what a device is and what can be done with it.
    public static let known: [Service] = [
        Service(port: 80, title: "Web page", scheme: "http"), Service(port: 443, title: "Web page, encrypted", scheme: "https"),
        Service(port: 22, title: "Remote login", scheme: "ssh"), Service(port: 445, title: "File sharing", scheme: "smb"),
        Service(port: 548, title: "File sharing (older Macs)", scheme: "afp"), Service(port: 5900, title: "Screen sharing", scheme: "vnc"),
        Service(port: 3389, title: "Remote desktop (Windows)", scheme: nil), Service(port: 631, title: "Printing", scheme: nil),
        Service(port: 9100, title: "Printing, direct", scheme: nil), Service(port: 7000, title: "AirPlay", scheme: nil),
        Service(port: 554, title: "Video stream", scheme: nil), Service(port: 1883, title: "Smart home messages", scheme: nil),
        Service(port: 8080, title: "Web page, second door", scheme: "http"), Service(port: 53, title: "Name lookups", scheme: nil),
        Service(port: 62078, title: "iPhone sync", scheme: nil),
    ]

    /// Where the service is opened from, e.g. "http://10.0.0.7:8080". Nil if it cannot be.
    public func address(on host: String) -> URL? {
        guard let scheme else { return nil }
        let isUsual = [("http", 80), ("https", 443), ("ssh", 22), ("smb", 445), ("afp", 548), ("vnc", 5900)].contains { $0.0 == scheme && $0.1 == Int(port) }
        return URL(string: "\(scheme)://\(host)" + (isUsual ? "" : ":\(port)"))
    }
}

/// Finds out what one device offers, when the user asks for a closer look at it. Nothing is
/// logged into and nothing is sent: a door is either opened or it is not.
public enum Services {
    /// - Returns: The known services the device answers on, in the order of the list.
    public static func offered(by host: String, among services: [Service] = Service.known, waiting seconds: TimeInterval = 0.7) -> [Service] {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return [] }
        // All doors are knocked on at once, and the answers are waited for together.
        var sockets: [(socket: Int32, service: Service)] = []
        defer { sockets.forEach { close($0.socket) } }
        for service in services.prefix(32) {
            let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard socket >= 0 else { continue }
            _ = fcntl(socket, F_SETFL, O_NONBLOCK)
            var target = address
            target.sin_port = service.port.bigEndian
            let result = withUnsafePointer(to: &target) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            if result == 0 || errno == EINPROGRESS { sockets.append((socket, service)) } else { close(socket) }
        }
        var open = Set<UInt16>(), waiting = sockets
        let deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + UInt64(seconds * 1_000_000_000)
        while !waiting.isEmpty {
            let now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
            guard now < deadline else { break }
            var entries = waiting.map { pollfd(fd: $0.socket, events: Int16(POLLOUT), revents: 0) }
            guard poll(&entries, nfds_t(entries.count), Int32((deadline - now) / 1_000_000 + 1)) > 0 else { break }
            for (index, entry) in entries.enumerated().reversed() where entry.revents != 0 {
                // Writable without an error on it means the door was opened.
                var failure: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(entry.fd, SOL_SOCKET, SO_ERROR, &failure, &size) == 0, failure == 0, entry.revents & Int16(POLLOUT) != 0 {
                    open.insert(waiting[index].service.port)
                }
                waiting.remove(at: index)
            }
        }
        return services.filter { open.contains($0.port) }
    }
}
