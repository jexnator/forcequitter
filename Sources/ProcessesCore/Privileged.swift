import ForcequitterKit

/// What the app may ask of the root helper for this module. Deliberately tiny: the helper derives
/// the processes to signal itself and never accepts pids or commands from the client.
public enum ProcessesCall: HelperCall {
    case terminate(Target, Verdict)
    case restore([LaunchdService])

    public typealias Reply = Outcome
    public static let namespace = "processes"

    /// Carries the call out. Runs inside the helper, as root.
    public func perform() -> Outcome {
        switch self {
        case .terminate(let target, let verdict):
            // Terminator validates the target again and derives the processes itself.
            return Terminator.run(target, verdict)
        case .restore(let services):
            services.filter { $0.domain == Launchd.systemDomain }.forEach(Launchd.restore)
            return Outcome()
        }
    }
}
