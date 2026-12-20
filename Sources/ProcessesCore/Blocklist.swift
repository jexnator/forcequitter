import Foundation
import ForcequitterKit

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

/// Persistence of the block rules.
public struct Blocklist: Sendable {
    private let store: Store<[BlockRule]>

    /// Defaults to `blocklist.json` in Forcequitter's folder under Application Support.
    public init(file: URL? = nil) {
        store = Store(file: file ?? Files.home.appending(path: "blocklist.json"))
    }

    public func load() -> [BlockRule] {
        store.load() ?? []
    }

    public func save(_ rules: [BlockRule]) throws {
        try store.save(rules)
    }
}
