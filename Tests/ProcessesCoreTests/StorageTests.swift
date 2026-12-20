import Foundation
import ForcequitterKit
import Testing
@testable import ProcessesCore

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

    @Test func aCallKeepsTheShapeOlderHelpersRead() throws {
        // A helper from before the envelope decodes exactly this JSON. As long as the shape holds,
        // an app update never meets a helper it cannot talk to.
        let call = ProcessesCall.terminate(Target(path: "/Applications/Foo.app"), .block)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        #expect(String(decoding: try encoder.encode(call), as: UTF8.self)
            == #"{"terminate":{"_0":{"path":"/Applications/Foo.app"},"_1":"block"}}"#)
        #expect(ProcessesCall.namespace == "processes")

        // Restoring only ever touches the system domain, whatever the app sends.
        let foreign = LaunchdService(domain: "gui/501", label: "com.vendor.agent")
        #expect(ProcessesCall.restore([foreign]).perform().services.isEmpty)
        // An invalid target is refused before anything is signalled.
        #expect(ProcessesCall.terminate(Target(path: "/sbin/launchd"), .kill).perform().killed == 0)
    }

    @Test(arguments: [("com.vendor.agent", true), ("homebrew.mxcl.postgresql@14", true), ("", false),
                      ("application.com.vendor.app.123.456", false), ("a/b", false), ("with space", false), ("new\nline", false)])
    func onlyWellFormedJobLabelsReachLaunchctl(label: String, expected: Bool) {
        #expect(Launchd.isManageable(label) == expected)
    }
}
