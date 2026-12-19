import Foundation
import XPC

/// What the app may ask of the privileged helper. Deliberately tiny: the helper derives the
/// processes to signal itself and never accepts pids or commands from the client.
public enum HelperRequest: Codable, Sendable {
    case terminate(Target, Verdict)
    case restore([LaunchdService])
}

/// Carries Codable values across XPC as JSON inside a single dictionary entry.
public enum Wire {
    private static let key = "body"

    public static func pack(_ value: some Encodable, into message: xpc_object_t) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            xpc_dictionary_set_data(message, key, base, bytes.count)
        }
    }

    public static func unpack<Value: Decodable>(_ type: Value.Type, from message: xpc_object_t) -> Value? {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else { return nil }
        var length = 0
        guard let bytes = xpc_dictionary_get_data(message, key, &length) else { return nil }
        return try? JSONDecoder().decode(type, from: Data(bytes: bytes, count: length))
    }
}
