import ForcequitterKit
import ProcessesCore
import ServiceManagement
@preconcurrency import XPC

/// Client side of the privileged helper: registration with macOS and the request transport.
enum RootAccess {
    enum State: Sendable {
        /// The build carries no team signature, so there is nothing the helper could trust.
        case unavailable
        case off
        /// Registered, but the user still has to allow it in System Settings › Login Items.
        case needsApproval
        case on
    }

    private static var service: SMAppService { .daemon(plistName: Identity.helper + ".plist") }

    static var state: State {
        guard Identity.team != nil else { return .unavailable }
        switch service.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    /// Registers the helper. macOS decides whether the user has to approve it first.
    static func enable() -> State {
        // An error here usually means "waiting for approval", which `state` reports more precisely.
        try? service.register()
        return state
    }

    static func disable() -> State {
        try? service.unregister()
        return state
    }

    static func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Sends one call and waits for the answer. Blocks, so call it off the main thread.
    /// Fails with `.unreachable` if the helper is not there or not the one we signed.
    static func send<Call: HelperCall>(_ call: Call) -> Result<Call.Reply, Failure> {
        guard let requirement = Identity.requirement(for: Identity.helper) else { return .failure(.unreachable) }
        var result: Result<Call.Reply, Failure> = .failure(.unreachable)
        // A helper left over from another version says so and exits. The second attempt then
        // reaches the one launchd starts from the current bundle.
        for _ in 0..<2 {
            let connection = xpc_connection_create_mach_service(Identity.helper, nil, UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
            // Pin the helper as well: nothing else may answer under this service name.
            guard xpc_connection_set_peer_code_signing_requirement(connection, requirement) == 0 else { return .failure(.unreachable) }
            xpc_connection_set_event_handler(connection) { _ in }
            xpc_connection_activate(connection)
            defer { xpc_connection_cancel(connection) }

            let message = xpc_dictionary_create_empty()
            guard Wire.pack(call, into: message) else { return .failure(.malformed) }
            result = Wire.unpack(Call.self, from: xpc_connection_send_message_with_reply_sync(connection, message))
            guard case .failure(.incompatible) = result else { break }
        }
        return result
    }
}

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
