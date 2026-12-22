import Darwin
import Foundation
import ProcessesCore

/// How a program is held back so that another one gets the machine.
public enum Restraint: String, Codable, Sendable {
    /// Marked as background work: macOS moves it to the efficiency cores, lowers its priority and
    /// throttles its disk and network use. The program keeps running and stays usable. Whatever
    /// it starts meanwhile is born with the same mark, and keeps it until that is taken off, too.
    case background
    /// Stopped where it stands, with every byte of its memory kept. It does nothing at all until
    /// it is let go; its windows do not respond meanwhile.
    case frozen
}

/// Holds processes back and lets them go again, with the two means macOS gives any user for
/// their own processes: the background flag and the stop signal. Nothing here needs root, and
/// nothing can be done to a process of another user.
public enum Throttle {
    /// Applies a restraint to one process. False if the process is not the user's own or is gone.
    @discardableResult
    public static func apply(_ restraint: Restraint, to pid: pid_t) -> Bool {
        guard isFair(pid) else { return false }
        switch restraint {
        case .background: return setpriority(PRIO_DARWIN_PROCESS, id_t(pid), PRIO_DARWIN_BG) == 0
        case .frozen: return kill(pid, SIGSTOP) == 0
        }
    }

    /// Takes a restraint off again. Safe to call for a process that was never held back.
    @discardableResult
    public static func lift(_ restraint: Restraint, from pid: pid_t) -> Bool {
        guard pid > 1 else { return false }
        switch restraint {
        case .background: return setpriority(PRIO_DARWIN_PROCESS, id_t(pid), 0) == 0
        case .frozen: return kill(pid, SIGCONT) == 0
        }
    }

    /// Never the session's own pillars, and never this app.
    private static func isFair(_ pid: pid_t) -> Bool {
        pid > 1 && pid != getpid()
    }
}

/// What is being held back right now, written down the moment it happens. A frozen process stays
/// frozen if the app that froze it disappears, so the list has to outlive the app: the next launch
/// reads it and lets everything go.
public struct Ledger: Codable, Equatable, Sendable {
    public var held: [Entry] = []

    public struct Entry: Codable, Equatable, Sendable {
        public let pid: pid_t
        /// Start time of the process, which tells it from a later one that got the same number.
        public let started: Double
        public let restraint: Restraint

        public init(pid: pid_t, started: Double, restraint: Restraint) {
            self.pid = pid
            self.started = started
            self.restraint = restraint
        }
    }

    public init() {}

    /// Lets go of everything that is still the process it was when it was held back, and of what
    /// slowed programs have started since.
    public func release() {
        let left = held.filter { Self.startTime(of: $0.pid) == $0.started }
        for entry in left { Throttle.lift(entry.restraint, from: entry.pid) }
        let slowed = left.filter { $0.restraint == .background }.map { Family.Head(pid: $0.pid, bundle: nil) }
        guard !slowed.isEmpty else { return }
        for pid in Family.sort(ProcessTable.snapshot(), to: slowed).values.joined() { Throttle.lift(.background, from: pid) }
    }

    /// When a process was started, in seconds since 1970. Nil once it is gone.
    public static func startTime(of pid: pid_t) -> Double? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let start = info.kp_proc.p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }
}

/// The last line of defence for frozen processes: should the app crash, they are let go from the
/// signal handler. Only the stop signal needs this. A background flag that is left on slows a
/// program down but breaks nothing, and the next launch takes it off.
public enum Lifeline {
    // Fixed storage that a signal handler may read: no allocation, no locks, no Swift runtime.
    nonisolated(unsafe) private static var frozen = UnsafeMutablePointer<pid_t>.allocate(capacity: capacity)
    nonisolated(unsafe) private static var count: Int32 = 0
    private static let capacity = 256
    nonisolated(unsafe) private static var isArmed = false

    /// Replaces the list of processes that have to be let go if the app dies.
    public static func guardFrozen(_ pids: [pid_t]) {
        count = 0
        for (index, pid) in pids.prefix(capacity).enumerated() { frozen[index] = pid }
        count = Int32(min(pids.count, capacity))
        guard !isArmed, !pids.isEmpty else { return }
        isArmed = true
        // Crashes only. Being asked to quit is the app's business: it ends cleanly and hands
        // everything back on the way out.
        for signal in [SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGFPE, SIGTRAP] {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = { number in
                // Async-signal-safe: plain memory and kill(2), nothing else.
                for index in 0..<Int(Lifeline.count) { kill(Lifeline.frozen[index], SIGCONT) }
                Darwin.signal(number, SIG_DFL)
                raise(number)
            }
            sigaction(signal, &action, nil)
        }
        atexit { for index in 0..<Int(Lifeline.count) { kill(Lifeline.frozen[index], SIGCONT) } }
    }
}
