import Foundation
import XPC

/// A request to the privileged helper. Every module that needs root declares its own call type in
/// its core target, next to the code that answers it. The transport only knows the namespace.
public protocol HelperCall: Codable, Sendable {
    associatedtype Reply: Codable & Sendable
    /// Routes the call inside the helper. One per module.
    static var namespace: String { get }
}

/// Why a call came back without a reply.
public enum Failure: String, Codable, Error, Sendable {
    /// No helper, not the one we signed, or no answer.
    case unreachable
    /// App and helper speak different versions of the wire format.
    case incompatible
    /// The helper has nothing registered for this namespace.
    case unsupported
    /// The request could not be decoded or was larger than any honest request.
    case malformed
    /// The helper understood the request and refused to carry it out.
    case refused
}

/// Asks the helper who it is. A round trip that changes nothing, used to check that root access
/// really works: `Forcequitter --check-helper`.
public struct Hello: HelperCall {
    public struct Reply: Codable, Sendable {
        public let version: Int64
        /// The user the helper runs as; 0 is root.
        public let user: UInt32
        public let namespaces: [String]

        public init(version: Int64, user: UInt32, namespaces: [String]) {
            self.version = version
            self.user = user
            self.namespaces = namespaces
        }
    }

    public static let namespace = "helper"

    public init() {}
}

/// Maps namespaces to the code that answers them. Built once when the helper starts.
public struct Router: Sendable {
    private var routes: [String: @Sendable (Data, Peer) -> Result<Data, Failure>] = [:]

    public init() {}

    /// Registers the handler of one namespace. A handler refuses a call by returning nil.
    public mutating func serve<Call: HelperCall>(_ type: Call.Type, _ handle: @escaping @Sendable (Call) -> Call.Reply?) {
        serve(type) { call, _ in handle(call) }
    }

    /// The same for a handler that holds something for the caller and needs to know when the
    /// caller is gone, see `Lease`.
    public mutating func serve<Call: HelperCall>(_ type: Call.Type, _ handle: @escaping @Sendable (Call, Peer) -> Call.Reply?) {
        routes[Call.namespace] = { body, peer in
            guard let call = try? JSONDecoder().decode(Call.self, from: body) else { return .failure(.malformed) }
            guard let reply = handle(call, peer) else { return .failure(.refused) }
            return (try? JSONEncoder().encode(reply)).map(Result.success) ?? .failure(.malformed)
        }
    }

    /// What this router answers, in alphabetical order.
    public var namespaces: [String] { routes.keys.sorted() }

    func route(_ namespace: String, _ body: Data, from peer: Peer) -> Result<Data, Failure> {
        routes[namespace]?(body, peer) ?? .failure(.unsupported)
    }
}

/// The wire format between app and helper: one XPC dictionary with the format version, the
/// namespace and the call as JSON. The helper never receives code, commands or keys to write,
/// only typed values that it validates itself.
public enum Wire {
    public static let version: Int64 = 4
    /// Upper bound for a request or a reply. Far above anything legitimate.
    static let limit = 256 * 1024

    private enum Key {
        static let version = "version", namespace = "namespace", body = "body", failure = "failure"
    }

    /// App side: writes a call into a message. False if the call cannot be encoded.
    public static func pack<Call: HelperCall>(_ call: Call, into message: xpc_object_t) -> Bool {
        guard let data = try? JSONEncoder().encode(call), data.count <= limit else { return false }
        xpc_dictionary_set_int64(message, Key.version, version)
        xpc_dictionary_set_string(message, Key.namespace, Call.namespace)
        set(data, in: message)
        return true
    }

    /// App side: reads what the helper sent back.
    public static func unpack<Call: HelperCall>(_ type: Call.Type, from reply: xpc_object_t) -> Result<Call.Reply, Failure> {
        // Anything but a dictionary is XPC reporting that the connection failed.
        guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY else { return .failure(.unreachable) }
        if let failure = xpc_dictionary_get_string(reply, Key.failure) {
            return .failure(Failure(rawValue: String(cString: failure)) ?? .incompatible)
        }
        // A reply with neither part comes from a helper that did not understand the request.
        guard let body = data(in: reply), let value = try? JSONDecoder().decode(Call.Reply.self, from: body) else {
            return .failure(.incompatible)
        }
        return .success(value)
    }

    /// Helper side: answers one message. Returns the failure it reported, if any.
    /// - Parameter peer: The connection the message came over.
    @discardableResult
    public static func answer(_ message: xpc_object_t, into reply: xpc_object_t, using router: Router, from peer: Peer = Peer()) -> Failure? {
        let result: Result<Data, Failure>
        if xpc_dictionary_get_int64(message, Key.version) != version {
            result = .failure(.incompatible)
        } else if let namespace = xpc_dictionary_get_string(message, Key.namespace), let body = data(in: message) {
            result = router.route(String(cString: namespace), body, from: peer)
        } else {
            result = .failure(.malformed)
        }
        switch result {
        case .success(let body) where body.count <= limit:
            set(body, in: reply)
            return nil
        case .success:
            xpc_dictionary_set_string(reply, Key.failure, Failure.malformed.rawValue)
            return .malformed
        case .failure(let failure):
            xpc_dictionary_set_string(reply, Key.failure, failure.rawValue)
            return failure
        }
    }

    private static func set(_ data: Data, in message: xpc_object_t) {
        data.withUnsafeBytes { bytes in
            // XPC rejects a null pointer even for an empty payload.
            guard let base = bytes.baseAddress else { return }
            xpc_dictionary_set_data(message, Key.body, base, bytes.count)
        }
    }

    private static func data(in message: xpc_object_t) -> Data? {
        var length = 0
        guard let bytes = xpc_dictionary_get_data(message, Key.body, &length), length <= limit else { return nil }
        return Data(bytes: bytes, count: length)
    }
}
