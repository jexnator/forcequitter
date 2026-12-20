import Dispatch
import ForcequitterKit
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
}
