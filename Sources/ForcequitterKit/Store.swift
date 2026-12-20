import Foundation

/// Where Forcequitter keeps its files.
public enum Files {
    /// `~/Library/Application Support/Forcequitter`
    public static let home = URL.applicationSupportDirectory.appending(path: "Forcequitter", directoryHint: .isDirectory)
}

/// One value kept as a small JSON file. Readable by a human, written atomically, and a damaged
/// file reads as "nothing stored" instead of taking the app down.
public struct Store<Value: Codable & Sendable>: Sendable {
    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    public func load() -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Value.self, from: data)
    }

    public func save(_ value: Value) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: file, options: .atomic)
    }
}
