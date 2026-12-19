import Foundation

/// A program the user has banned from running.
public struct BlockRule: Codable, Identifiable, Equatable, Sendable {
    public var id: String { target.path }
    public let target: Target
    public let name: String
    /// Lets the app recognise the same bundle at a different path (moved or translocated copies).
    public let bundleID: String?
    public let since: Date
    /// launchd jobs disabled for this rule; restored when the rule is lifted.
    public var services: [LaunchdService]
    /// Launch attempts stopped so far.
    public var strikes: Int

    public init(target: Target, name: String, bundleID: String?, since: Date = Date(),
                services: [LaunchdService] = [], strikes: Int = 0) {
        self.target = target
        self.name = name
        self.bundleID = bundleID
        self.since = since
        self.services = services
        self.strikes = strikes
    }
}

/// Persistence of the block rules as a small JSON file.
public struct Blocklist: Sendable {
    public let file: URL

    /// Defaults to `~/Library/Application Support/Forcequitter/blocklist.json`.
    public init(file: URL? = nil) {
        self.file = file ?? URL.applicationSupportDirectory.appending(path: "Forcequitter/blocklist.json")
    }

    public func load() -> [BlockRule] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? Self.decoder.decode([BlockRule].self, from: data)) ?? []
    }

    public func save(_ rules: [BlockRule]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(rules).write(to: file, options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
