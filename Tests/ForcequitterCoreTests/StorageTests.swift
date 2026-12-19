import Foundation
import Testing
import XPC
@testable import ForcequitterCore

@Suite struct StorageTests {
    @Test func blocklistRoundTrips() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)/nested/blocklist.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent()) }
        let blocklist = Blocklist(file: file)
        #expect(blocklist.load().isEmpty)

        let rules = [
            BlockRule(target: Target(path: "/Applications/Foo.app"), name: "Foo", bundleID: "com.vendor.foo",
                      since: Date(timeIntervalSince1970: 1_800_000_000),
                      services: [LaunchdService(domain: "gui/501", label: "com.vendor.foo.agent")], strikes: 3),
            BlockRule(target: Target(path: "/Library/Vendor/daemon"), name: "daemon", bundleID: nil,
                      since: Date(timeIntervalSince1970: 1_800_000_100)),
        ]
        try blocklist.save(rules)
        #expect(blocklist.load() == rules)
    }

    @Test func aDamagedBlocklistLoadsAsEmpty() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("{ not json".utf8).write(to: file)
        #expect(Blocklist(file: file).load().isEmpty)
    }

    @Test func requestsSurviveTheWire() throws {
        let message = xpc_dictionary_create_empty()
        let request = HelperRequest.terminate(Target(path: "/Applications/Foo.app"), .block)
        Wire.pack(request, into: message)
        guard case .terminate(let target, let verdict) = try #require(Wire.unpack(HelperRequest.self, from: message)) else {
            Issue.record("wrong request decoded")
            return
        }
        #expect(target.path == "/Applications/Foo.app" && verdict == .block)
        #expect(Wire.unpack(Outcome.self, from: xpc_dictionary_create_empty()) == nil)
    }

    @Test(arguments: [("com.vendor.agent", true), ("homebrew.mxcl.postgresql@14", true), ("", false),
                      ("application.com.vendor.app.123.456", false), ("a/b", false), ("with space", false), ("new\nline", false)])
    func onlyWellFormedJobLabelsReachLaunchctl(label: String, expected: Bool) {
        #expect(Launchd.isManageable(label) == expected)
    }
}
