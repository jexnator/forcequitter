import Darwin
import ForcequitterKit
import Foundation
import ProcessesCore

/// A TCP port that a process is listening on.
public struct ListeningPort: Identifiable, Hashable, Sendable {
    public let port: UInt16
    public let pid: pid_t
    /// Path of the executable that holds the port.
    public let path: String
    /// Bound to this Mac only, not reachable from the network.
    public let isLocal: Bool
    /// It may be ended without root access.
    public let isOwn: Bool
    /// The folder it was started in, for a tool that has one: which of five servers this is.
    public let folder: String?

    public var id: String { "\(port)-\(pid)" }
    /// The executable's name, as a developer knows it: `node`, `postgres`.
    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }

    public init(port: UInt16, pid: pid_t, path: String, isLocal: Bool, isOwn: Bool = true, folder: String? = nil) {
        self.port = port
        self.pid = pid
        self.path = path
        self.isLocal = isLocal
        self.isOwn = isOwn
        self.folder = folder
    }
}

/// A service of macOS that waits for connections, under the name it has in System Settings and
/// with the page that switches it off. Ending its process would only have macOS start it again.
public enum SystemService: String, CaseIterable, Sendable {
    case remoteLogin = "Remote Login", fileSharing = "File Sharing", screenSharing = "Screen Sharing"
    case remoteManagement = "Remote Management", scripting = "Remote Application Scripting", printerSharing = "Printer Sharing"
    case airPlay = "AirPlay Receiver", handoff = "Handoff"

    /// The page of System Settings that has its switch.
    public var page: String {
        switch self {
        case .airPlay, .handoff: "com.apple.AirDrop-Handoff-Settings.extension"
        default: "com.apple.Sharing-Settings.extension"
        }
    }

    init?(_ listener: ListeningPort) {
        // launchd holds the port of a service until somebody calls.
        switch (listener.path, listener.port) {
        case ("/sbin/launchd", 22), ("/usr/sbin/sshd", _): self = .remoteLogin
        case ("/sbin/launchd", 445), ("/usr/sbin/smbd", _): self = .fileSharing
        case ("/sbin/launchd", 5900): self = .screenSharing
        case ("/sbin/launchd", 3283): self = .remoteManagement
        case ("/sbin/launchd", 3031): self = .scripting
        case ("/usr/sbin/cupsd", _): self = .printerSharing
        case ("/usr/libexec/rapportd", _): self = .handoff
        case (let path, 5000), (let path, 7000):
            guard path.hasSuffix("/ControlCenter.app/Contents/MacOS/ControlCenter") else { return nil }
            self = .airPlay
        default: return nil
        }
    }
}

public extension ListeningPort {
    /// The service of macOS behind it, if it is one with a switch.
    var service: SystemService? { SystemService(self) }
}

/// Finds out who is listening on which port, and ends a listener.
public enum Ports {
    /// Every listener on this Mac, one entry per port and process however many addresses it is
    /// bound to: it is reachable from the network as soon as one of them is.
    public static func listening() -> [ListeningPort] {
        let heard = Socket.listening()
        // Without the word of the tool there is still what the kernel tells about one's own processes.
        let sockets = heard.isEmpty ? ProcessTable.pids().flatMap(sockets) : heard
        return Dictionary(grouping: sockets) { [Int32($0.port), $0.pid] }.values.compactMap { same in
            guard let path = Executable.path(of: same[0].pid) else { return nil }
            // A signal of zero asks whether one may, and does nothing.
            let isOwn = kill(same[0].pid, 0) == 0
            return ListeningPort(port: same[0].port, pid: same[0].pid, path: path, isLocal: same.allSatisfy(\.isLocal), isOwn: isOwn,
                                 folder: isOwn && !path.contains(".app/") ? folder(of: same[0].pid) : nil)
        }
        .sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    /// Asks a listener to end, and makes it if it does not listen. Returns false if it belongs
    /// to someone else or is gone already.
    @discardableResult
    public static func end(_ listener: ListeningPort) -> Bool {
        let pid = listener.pid
        // The number may have gone to another process since the list was read: it has to be the one that holds the port.
        guard pid > 1, pid != getpid(), sockets(of: pid).contains(where: { $0.port == listener.port }), kill(pid, SIGTERM) == 0 else { return false }
        // A server gets a moment to close its connections before it is ended for good.
        for _ in 0..<10 {
            usleep(50_000)
            if kill(pid, 0) != 0 { return true }
        }
        return kill(pid, SIGKILL) == 0
    }

    /// The listening sockets of one process. The kernel tells its owner, and nobody else but root.
    static func sockets(of pid: pid_t) -> [Socket] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, size)
        guard used > 0 else { return [] }
        return descriptors.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride).compactMap { descriptor in
            var socket = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard descriptor.proc_fdtype == PROX_FDTYPE_SOCKET, proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &socket, length) == length,
                  socket.psi.soi_kind == SOCKINFO_TCP, socket.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { return nil }
            let endpoint = socket.psi.soi_proto.pri_tcp.tcpsi_ini
            // The port is kept in network byte order in the low sixteen bits.
            let port = UInt16(truncatingIfNeeded: endpoint.insi_lport).bigEndian
            return port > 0 ? Socket(pid: pid, name: String(descriptor.proc_fd), port: port, isListening: true, isLocal: isLoopback(endpoint), bytes: 0) : nil
        }
    }

    /// True for a socket bound to 127.0.0.1 or ::1.
    private static func isLoopback(_ endpoint: in_sockinfo) -> Bool {
        if endpoint.insi_vflag & UInt8(INI_IPV4) != 0 {
            return endpoint.insi_laddr.ina_46.i46a_addr4.s_addr == UInt32(INADDR_LOOPBACK).bigEndian
        }
        let address = endpoint.insi_laddr.ina_6
        return withUnsafeBytes(of: address) { bytes in bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1 }
    }

    /// Where a process works. Nil for one that never chose a place, which is the top of the disk.
    private static func folder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
        return path.isEmpty || path == "/" ? nil : path
    }
}
