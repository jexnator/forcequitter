import ForcequitterKit

/// What the app may ask of the root helper for this module. Deliberately tiny: the helper derives
/// the processes to signal itself and never accepts pids or commands from the client.
public enum ProcessesCall: HelperCall {
    case terminate(Target, Verdict)
    case restore([LaunchdService])
    /// Loads jobs of the whole Mac again that were unloaded with their program, by label. The
    /// helper takes the files from its own notes, never from the caller.
    case reload([String])

    public typealias Reply = Outcome
    public static let namespace = "processes"

    /// Carries the call out. Runs inside the helper, as root.
    public func perform() -> Outcome {
        perform(notes: Unloadings())
    }

    /// - Parameter notes: Where the helper keeps what it unloaded.
    func perform(notes: Unloadings) -> Outcome {
        switch self {
        case .terminate(let target, let verdict):
            // Terminator validates the target again and derives the processes itself.
            let outcome = Terminator.run(target, verdict)
            // What is quit may be started again; what is blocked comes back by being unblocked.
            if verdict == .quit { notes.add((outcome.unloaded ?? []).filter { $0.service.domain == Launchd.systemDomain }) }
            return outcome
        case .restore(let services):
            services.filter { $0.domain == Launchd.systemDomain }.forEach(Launchd.restore)
            return Outcome()
        case .reload(let labels):
            var outcome = Outcome(), known = notes.load()
            outcome.loaded = []
            outcome.refused = []
            for label in labels {
                guard let job = known.first(where: { $0.service.label == label && $0.service.domain == Launchd.systemDomain }) else {
                    outcome.refused?.append(Refusal(label: label, reason: .unknown))
                    continue
                }
                if let reason = Launchd.load(job) {
                    outcome.refused?.append(Refusal(label: label, reason: reason))
                } else {
                    outcome.loaded?.append(job.service)
                    known.removeAll { $0.service == job.service }
                }
            }
            notes.remove(outcome.loaded ?? [])
            return outcome
        }
    }
}
