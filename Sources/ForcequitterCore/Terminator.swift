import Darwin

/// What to end: a bundle with everything inside it, or one bare executable.
public struct Target: Codable, Hashable, Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    /// Bundles own every executable below them; anything else matches exactly,
    /// so a directory such as `/Library` can never stand in for all of its contents.
    public func contains(_ executable: String) -> Bool {
        executable == path || (Location.isBundle(path) && executable.hasPrefix(path + "/"))
    }

    /// Refuses relative or traversing paths and the processes the session depends on.
    public var isValid: Bool {
        path.hasPrefix("/") && path.count > 1 && !path.hasSuffix("/")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
            && !Location.isCritical(path)
    }
}

public enum Verdict: String, Codable, Sendable {
    /// SIGKILL only. launchd may bring the program back, which is what system services need.
    case kill
    /// Also unloads its launchd jobs, so it stays gone until the next login or manual start.
    case quit
    /// Also disables its launchd jobs, so it stays gone for good.
    case block
}

/// Result of one termination run.
public struct Outcome: Codable, Sendable {
    /// Signals delivered.
    public var killed = 0
    /// Processes the caller may not signal: owned by another user or shielded by the system.
    public var denied: [pid_t] = []
    /// Processes of the target still alive when the run ended.
    public var remaining = 0
    /// launchd jobs unloaded (and disabled when blocking).
    public var services: [LaunchdService] = []

    public init() {}

    /// Folds in the result of a second, more privileged run over the same target.
    public mutating func merge(_ other: Outcome) {
        killed += other.killed
        denied = other.denied
        remaining = other.remaining
        services += other.services.filter { !services.contains($0) }
    }
}

/// Ends a program for real: its launchd jobs, all of its processes and everything they spawned.
public enum Terminator {
    private static let rounds = 6
    private static let settle: useconds_t = 30_000

    /// Runs with the caller's privileges. Processes that need more end up in `Outcome.denied`,
    /// so the same call can be repeated by the root helper.
    public static func run(_ target: Target, _ verdict: Verdict) -> Outcome {
        var outcome = Outcome()
        guard target.isValid else { return outcome }
        let verdict = Location.isSystem(target.path) ? .kill : verdict
        var signalled = Set<pid_t>(), denied = Set<pid_t>()

        // Several rounds, because watchdogs restart each other: whatever shows up after a round dies
        // in the next. A plain kill takes one round, since launchd is meant to bring the program back.
        for _ in 0..<(verdict == .kill ? 1 : rounds) {
            let victims = family(of: target, in: ProcessTable.snapshot()).filter { !denied.contains($0.pid) }
            if victims.isEmpty { break }

            if verdict != .kill {
                let jobs = Launchd.running()
                for service in victims.compactMap({ jobs[$0.pid] }) where !outcome.services.contains(service) {
                    // Disable first, so nothing can load the job again between the two calls.
                    if verdict == .block { Launchd.disable(service) }
                    Launchd.unload(service)
                    outcome.services.append(service)
                }
            }
            for victim in victims {
                if kill(victim.pid, SIGKILL) == 0 {
                    signalled.insert(victim.pid)
                } else if errno == EPERM {
                    denied.insert(victim.pid)
                }
            }
            usleep(settle)
        }

        var alive = Set(family(of: target, in: ProcessTable.snapshot()).map(\.pid))
        // After a plain kill, a fresh instance started by launchd is the expected result, not a survivor.
        if verdict == .kill { alive.formIntersection(signalled.union(denied)) }
        outcome.killed = signalled.count
        outcome.denied = denied.intersection(alive).sorted()
        outcome.remaining = alive.count
        return outcome
    }

    /// The target's own processes plus all of their descendants, minus what must never be signalled.
    static func family(of target: Target, in table: [ProcessEntry]) -> [ProcessEntry] {
        var family = Set(table.lazy.filter { target.contains($0.path) }.map(\.pid))
        guard !family.isEmpty else { return [] }
        var grew = true
        while grew {
            grew = false
            for entry in table where family.contains(entry.parent) && family.insert(entry.pid).inserted { grew = true }
        }
        let own = getpid()
        return table.filter { family.contains($0.pid) && $0.pid > 1 && $0.pid != own && !Location.isCritical($0.path) }
    }
}
