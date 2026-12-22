import Darwin

/// The file a running process was started from.
public enum Executable {
    /// Nil once the process is gone, and for the kernel itself.
    public static func path(of pid: pid_t) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count)) > 0 ? String(cString: buffer.baseAddress!) : nil
        }
    }
}
