import Foundation

/// Where Forcequitter keeps its files.
public enum Files {
    /// `~/Library/Application Support/Forcequitter`, unless `FORCEQUITTER_HOME` names another folder.
    public static let home = home(in: ProcessInfo.processInfo.environment)

    /// The override lets a measurement or a manual test run against a folder of its own instead of
    /// the user's block list and settings. Only an absolute path counts.
    static func home(in environment: [String: String]) -> URL {
        if let folder = environment["FORCEQUITTER_HOME"], folder.hasPrefix("/") {
            return URL(fileURLWithPath: folder, isDirectory: true)
        }
        return URL.applicationSupportDirectory.appending(path: "Forcequitter", directoryHint: .isDirectory)
    }
}

/// One value kept as a small JSON file. Readable by a human, written atomically, and a file that
/// cannot be read counts as "nothing stored" instead of taking the app down.
public struct Store<Value: Codable & Sendable>: Sendable {
    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    public func load() -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let value = try? decoder.decode(Value.self, from: data) { return value }
        // Whatever is saved next takes its place. What somebody has set must not be gone with it.
        try? data.write(to: file.appendingPathExtension("unreadable"), options: .atomic)
        return nil
    }

    public func save(_ value: Value) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: file, options: .atomic)
    }
}
