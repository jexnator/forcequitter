import ForcequitterKit
import Foundation
import ServiceManagement
@preconcurrency import XPC

/// An open line to the helper for one kind of call, as a module sees it. What the helper holds
/// for the app it holds for as long as the line is up; closing it gives everything back.
public struct HelperLine<Call: HelperCall>: Sendable {
    /// Sends a call and waits for the answer. Nil if the helper did not give one.
    public var send: @Sendable (Call) async -> Call.Reply?
    public var close: @Sendable () -> Void

    public init(send: @escaping @Sendable (Call) async -> Call.Reply?, close: @escaping @Sendable () -> Void) {
        self.send = send
        self.close = close
    }

    /// Opens a line to the real helper. Nil for a build without a team signature.
    /// - Parameter onLoss: The line went down without being closed: the helper took back what it
    ///   held, or is gone. Called once, on a background queue.
    public static func open(onLoss: @escaping @Sendable () -> Void) -> HelperLine? {
        guard let session = RootAccess.Session(onLoss: onLoss) else { return nil }
        return HelperLine(send: { call in await background { try? session.send(call).get() } }, close: { session.close() })
    }

    /// One question to the helper without a line.
    public static func ask(_ call: Call) async -> Call.Reply? {
        await background { try? RootAccess.send(call).get() }
    }
}

/// Runs work that blocks on a background queue and waits for it without blocking the caller.
public func background<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
}

/// Client side of the privileged helper: registration with macOS and the transport for calls.
public enum RootAccess {
    public enum State: Sendable {
        /// The build carries no team signature, so there is nothing the helper could trust.
        case unavailable
        case off
        /// Registered, but the user still has to allow it in System Settings › Login Items.
        case needsApproval
        case on
    }

    private static var service: SMAppService { .daemon(plistName: Identity.helper + ".plist") }

    public static var state: State {
        guard Identity.team != nil else { return .unavailable }
        switch service.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    /// Registers the helper. macOS decides whether the user has to approve it first.
    public static func enable() -> State {
        // An error here usually means "waiting for approval", which `state` reports more precisely.
        try? service.register()
        return state
    }

    public static func disable() -> State {
        try? service.unregister()
        return state
    }

    public static func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// A line to the helper that stays open. What the helper holds for the app (fan speeds, see
    /// `Lease`) it holds for as long as this line is up: closing it, quitting or crashing gives
    /// everything back. Nothing has to be polled for that.
    public final class Session: @unchecked Sendable {
        private let connection: xpc_connection_t
        private let lock = NSLock()
        private var isClosed = false

        /// Nil if the build carries no team signature.
        /// - Parameter onLoss: The line went down without `close` being called: the helper took
        ///   back what it held, or died. Called on a background queue, once.
        public init?(onLoss: @escaping @Sendable () -> Void) {
            guard let requirement = Identity.requirement(for: Identity.helper) else { return nil }
            connection = xpc_connection_create_mach_service(Identity.helper, nil, UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
            guard xpc_connection_set_peer_code_signing_requirement(connection, requirement) == 0 else { return nil }
            xpc_connection_set_event_handler(connection) { [weak self] event in
                guard xpc_get_type(event) == XPC_TYPE_ERROR, let self, lock.withLock({ let was = self.isClosed; self.isClosed = true; return !was }) else { return }
                xpc_connection_cancel(connection)
                onLoss()
            }
            xpc_connection_activate(connection)
        }

        deinit {
            close()
        }

        /// Sends one call over the line and waits for the answer. Blocks, so call it off the main thread.
        public func send<Call: HelperCall>(_ call: Call) -> Result<Call.Reply, Failure> {
            guard !lock.withLock({ isClosed }) else { return .failure(.unreachable) }
            let message = xpc_dictionary_create_empty()
            guard Wire.pack(call, into: message) else { return .failure(.malformed) }
            return Wire.unpack(Call.self, from: xpc_connection_send_message_with_reply_sync(connection, message))
        }

        /// Hangs up. The helper takes back whatever it held for this line.
        public func close() {
            guard lock.withLock({ let was = isClosed; isClosed = true; return !was }) else { return }
            xpc_connection_cancel(connection)
        }
    }

    /// Sends one call and waits for the answer. Blocks, so call it off the main thread.
    /// Fails with `.unreachable` if the helper is not there or not the one we signed.
    public static func send<Call: HelperCall>(_ call: Call) -> Result<Call.Reply, Failure> {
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
