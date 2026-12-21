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

/// Why a program is still running after a termination run.
public enum Obstacle: String, Codable, Sendable {
    /// It belongs to another user and the caller is not root. The root helper can end it.
    case privilege
    /// The kernel refused the signal although the sender was entitled to send it. That is the work
    /// of an Endpoint Security client: security products use one to protect themselves.
    case shielded
    /// It is a system extension. macOS starts and supervises these itself.
    case systemExtension
    /// It died, and something out of reach started it again.
    case revived
    /// The root helper was needed and did not answer.
    case unreachable

    /// Classifies what is left of a target.
    /// - Parameters:
    ///   - refused: Processes that answered the signal with EPERM.
    ///   - sender: The user who sent the signals.
    static func of(_ survivors: [ProcessEntry], refused: Set<pid_t>, sender: uid_t) -> Obstacle? {
        guard !survivors.isEmpty else { return nil }
        if survivors.allSatisfy({ Location.isSystemExtension($0.path) }) { return .systemExtension }
        let denied = survivors.filter { refused.contains($0.pid) }
        // Unix permissions explain a refusal only if the sender is not root and the process is not its own.
        if denied.contains(where: { sender == 0 || $0.uid == sender }) { return .shielded }
        return denied.isEmpty ? .revived : .privilege
    }
}

/// Result of one termination run.
public struct Outcome: Codable, Sendable {
    /// Signals delivered.
    public var killed = 0
    /// Processes that refused the signal and are still running.
    public var denied: [pid_t] = []
    /// Processes of the target still alive when the run ended.
    public var remaining = 0
    /// launchd jobs unloaded (and disabled when blocking).
    public var services: [LaunchdService] = []
    /// The same jobs with what it takes to load each again. Nil from a helper that takes no notes yet.
    public var unloaded: [Unloaded]?
    /// Jobs that were loaded again, when that was what was asked for.
    public var loaded: [LaunchdService]?
    /// Jobs that were not loaded again, and why.
    public var refused: [Refusal]?
    /// Why something is still running; nil if nothing is.
    public var obstacle: Obstacle?
    /// Who shields the program, if `obstacle` is `.shielded` and it could be worked out.
    public var guardian: String?

    public init() {}

    /// Folds in the result of a second, privileged run over the same target.
    public mutating func merge(_ other: Outcome) {
        killed += other.killed
        denied = other.denied
        remaining = other.remaining
        services += other.services.filter { !services.contains($0) }
        unloaded = (unloaded ?? []) + (other.unloaded ?? []).filter { unloaded?.contains($0) != true }
        // A helper from an older build does not classify. Whatever refused it, refused root.
        obstacle = other.obstacle ?? (other.remaining == 0 ? nil : other.denied.isEmpty ? .revived : .shielded)
    }
}

/// Ends a program for real: its launchd jobs, all of its processes and everything they spawned.
public enum Terminator {
    private static let rounds = 6
    private static let settle: useconds_t = 30_000

    /// Runs with the caller's privileges. If processes of another user remain, `Outcome.obstacle`
    /// says so, and the same call can be repeated by the root helper.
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
                    // Taken down while launchd still has it: what it takes to load the job again.
                    let note = Launchd.note(service, of: Location.isBundle(target.path) ? target.path : nil)
                    // Disable first, so nothing can load the job again between the two calls.
                    if verdict == .block { Launchd.disable(service) }
                    Launchd.unload(service)
                    outcome.services.append(service)
                    outcome.unloaded = (outcome.unloaded ?? []) + [note]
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

        var survivors = family(of: target, in: ProcessTable.snapshot())
        // After a plain kill, a fresh instance started by launchd is the expected result, not a survivor.
        if verdict == .kill { survivors.removeAll { !signalled.contains($0.pid) && !denied.contains($0.pid) } }
        outcome.killed = signalled.count
        outcome.denied = survivors.map(\.pid).filter(denied.contains).sorted()
        outcome.remaining = survivors.count
        outcome.obstacle = Obstacle.of(survivors, refused: denied, sender: getuid())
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
