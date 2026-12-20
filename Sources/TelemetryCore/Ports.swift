import Darwin
import Foundation

/// A TCP port that a process is listening on.
public struct ListeningPort: Identifiable, Hashable, Sendable {
    public let port: UInt16
    public let pid: pid_t
    /// Path of the executable that holds the port.
    public let path: String
    /// Bound to this Mac only, not reachable from the network.
    public let isLocal: Bool

    public var id: String { "\(port)-\(pid)" }
    /// The executable's name, as a developer knows it: `node`, `postgres`.
    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }

    public init(port: UInt16, pid: pid_t, path: String, isLocal: Bool) {
        self.port = port
        self.pid = pid
        self.path = path
        self.isLocal = isLocal
    }
}

/// Finds out who is listening on which port, and ends a listener.
///
/// The kernel hands out the sockets of a process to its owner. So this lists what the user's own
/// programs listen on, which is where development servers live; services of other users stay
/// out of sight, and out of reach.
public enum Ports {
    public static func listening() -> [ListeningPort] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        var found = Set<ListeningPort>()
        for pid in pids.prefix(max(count, 0)) where pid > 0 {
            for port in ports(of: pid) { found.insert(port) }
        }
        return found.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    /// Asks a process to end, and makes it if it does not listen. Returns false if the process
    /// belongs to someone else or is gone already.
    @discardableResult
    public static func end(_ pid: pid_t) -> Bool {
        guard pid > 1, pid != getpid(), kill(pid, SIGTERM) == 0 else { return false }
        // A server gets a moment to close its connections before it is ended for good.
        for _ in 0..<10 {
            usleep(50_000)
            if kill(pid, 0) != 0 { return true }
        }
        return kill(pid, SIGKILL) == 0
    }

    private static func ports(of pid: pid_t) -> [ListeningPort] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, size)
        guard used > 0 else { return [] }
        var ports: [ListeningPort] = []
        var path: String?
        for descriptor in descriptors.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride) where descriptor.proc_fdtype == PROX_FDTYPE_SOCKET {
            var socket = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &socket, length) == length,
                  socket.psi.soi_kind == SOCKINFO_TCP, socket.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let endpoint = socket.psi.soi_proto.pri_tcp.tcpsi_ini
            // The port is kept in network byte order in the low sixteen bits.
            let port = UInt16(truncatingIfNeeded: endpoint.insi_lport).bigEndian
            guard port > 0 else { continue }
            if path == nil { path = executable(of: pid) }
            ports.append(ListeningPort(port: port, pid: pid, path: path ?? "", isLocal: isLoopback(endpoint)))
        }
        return ports
    }

    /// True for a socket bound to 127.0.0.1 or ::1.
    private static func isLoopback(_ endpoint: in_sockinfo) -> Bool {
        if endpoint.insi_vflag & UInt8(INI_IPV4) != 0 {
            return endpoint.insi_laddr.ina_46.i46a_addr4.s_addr == UInt32(INADDR_LOOPBACK).bigEndian
        }
        let address = endpoint.insi_laddr.ina_6
        return withUnsafeBytes(of: address) { bytes in bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1 }
    }

    private static func executable(of pid: pid_t) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count)) > 0 ? String(cString: buffer.baseAddress!) : nil
        }
    }
}
