import Darwin

/// One running process, limited to what an unprivileged caller may learn about any process.
public struct ProcessEntry: Hashable, Sendable {
    public let pid: pid_t
    public let parent: pid_t
    public let uid: uid_t
    public let path: String
    /// It was told to stand still, and stands still until it is told to go on.
    public let isStopped: Bool

    public init(pid: pid_t, parent: pid_t, uid: uid_t, path: String, isStopped: Bool = false) {
        self.pid = pid
        self.parent = parent
        self.uid = uid
        self.path = path
        self.isStopped = isStopped
    }
}

/// Read access to the kernel's process table.
public enum ProcessTable {
    /// Every process that has an executable on disk. One sysctl returns the whole table,
    /// including owner and parent of processes that belong to other users.
    public static func snapshot() -> [ProcessEntry] {
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        let stride = MemoryLayout<kinfo_proc>.stride
        // The table can grow between sizing and reading it; retry with fresh headroom.
        for _ in 0..<3 {
            var size = 0
            guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return [] }
            var table = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
            size = table.count * stride
            guard sysctl(&name, 3, &table, &size, nil, 0) == 0 else { continue }
            return table.prefix(size / stride).compactMap { info in
                let pid = info.kp_proc.p_pid
                guard pid > 0, let path = path(of: pid) else { return nil }
                return ProcessEntry(pid: pid, parent: info.kp_eproc.e_ppid, uid: info.kp_eproc.e_ucred.cr_uid, path: path,
                                    isStopped: info.kp_proc.p_stat == CChar(SSTOP))
            }
        }
        return []
    }

    /// Identifiers of all live processes; cheap enough to call on every fork.
    public static func pids() -> [pid_t] {
        var capacity = 4096
        while true {
            let pids = [pid_t](unsafeUninitializedCapacity: capacity) { buffer, count in
                count = max(0, Int(proc_listallpids(buffer.baseAddress, Int32(capacity * MemoryLayout<pid_t>.stride))))
            }
            if pids.count < capacity { return pids }
            capacity *= 2
        }
    }

    /// Executable path of a process, nil once it is gone (or for the kernel itself).
    public static func path(of pid: pid_t) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count)) > 0 ? String(cString: buffer.baseAddress!) : nil
        }
    }
}
