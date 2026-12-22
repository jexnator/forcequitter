import Darwin
import Dispatch
import ForcequitterKit
import Foundation
import ModuleKit
import ProcessesCore

/// Runs blocking process work off the main thread, one job at a time.
enum Engine {
    private static let queue = DispatchQueue(label: "ch.jexnator.forcequitter.engine", qos: .userInitiated)

    static func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// One look at the Mac.
    struct Look: Sendable {
        let programs: [Program]
        /// What each process has used so far, as far as it may be read.
        let usages: [pid_t: Usage]
        let at: TimeInterval
    }

    /// How far a look reaches into what belongs to other users.
    enum Reach: Sendable {
        /// Not at all, which takes a few milliseconds.
        case own
        /// Their processor time, which anyone may know.
        case time
        /// All of it, read by the root helper.
        case all
    }

    /// What runs, and what it has used so far.
    static func look(_ frontends: [pid_t: Frontend], excluding own: String?, reach: Reach) -> Look {
        let table = ProcessTable.snapshot()
        let now = ProcessInfo.processInfo.systemUptime, user = getuid()
        var usages = Usage.read(table.lazy.map(\.pid))
        if reach != .own {
            let told = reach == .all ? try? RootAccess.send(UsageCall(reader: user)).get() : nil
            usages.merge(told ?? Usage.overheard(by: user)) { own, _ in own }
        }
        return Look(programs: Program.group(table, frontends: frontends, excluding: own), usages: usages, at: now)
    }

    /// Ends a target with the user's privileges first. Only what belongs to another user goes to
    /// the root helper; a program that is shielded would refuse root just the same.
    static func terminate(_ target: Target, _ verdict: Verdict, escalate: Bool) -> Outcome {
        var outcome = Terminator.run(target, verdict)
        if escalate, outcome.obstacle == .privilege {
            if case .success(let privileged) = RootAccess.send(ProcessesCall.terminate(target, verdict)) {
                outcome.merge(privileged)
            } else {
                outcome.obstacle = .unreachable
            }
        }
        if outcome.obstacle == .shielded { outcome.guardian = Guardian.name(shielding: target) }
        return outcome
    }

    /// Loads the jobs again that were unloaded with a program, services before its interface:
    /// those of the whole Mac through the root helper, which goes by its own notes, the user's
    /// own right here.
    /// - Returns: The jobs that are not loaded, each with what stood in the way.
    static func reload(_ entry: Ended, escalate: Bool) -> [Refusal] {
        let order = entry.order, system = order.filter { $0.service.domain == Launchd.systemDomain && !Launchd.isLoaded($0.service) }
        var refused: [Refusal] = []
        if !system.isEmpty {
            if !escalate {
                refused += system.map { Refusal(label: $0.service.label, reason: .privilege) }
            } else if case .success(let outcome) = RootAccess.send(ProcessesCall.reload(system.map(\.service.label))) {
                refused += outcome.refused ?? []
            } else {
                refused += system.map { Refusal(label: $0.service.label, reason: .unreachable) }
            }
        }
        let bundle = Location.isBundle(entry.target.path) ? entry.target.path : nil
        for job in order where job.service.domain != Launchd.systemDomain {
            // Only the session this app runs in is its own to load jobs into.
            let reason = job.service.domain == Launchd.domain ? Launchd.load(job, bundle: bundle) : .unsafe
            if let reason { refused.append(Refusal(label: job.service.label, reason: reason)) }
        }
        return refused
    }

    /// Whether a program runs, looking again for a moment where a job was just loaded that
    /// brings it up: launchd starts it a blink later.
    static func isRunning(_ target: Target, waiting: Bool) -> Bool {
        for attempt in 0..<(waiting ? 20 : 1) {
            if attempt > 0 { usleep(100_000) }
            if ProcessTable.snapshot().contains(where: { target.contains($0.path) }) { return true }
        }
        return false
    }

    /// Which of the jobs of a program are loaded again.
    static func isBack(_ entry: Ended) -> Bool {
        entry.jobs.allSatisfy { Launchd.isLoaded($0.service) }
    }
}
