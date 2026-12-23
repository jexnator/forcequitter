import Foundation
import Testing
@testable import ForcequitterKit

@Suite struct StoreTests {
    private struct Note: Codable, Equatable, Sendable {
        var text: String
        var since: Date
    }

    @Test func aValueRoundTripsThroughFoldersThatDoNotExistYet() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Store<[Note]>(file: root.appending(path: "nested/notes.json"))
        #expect(store.load() == nil)

        let notes = [Note(text: "first", since: Date(timeIntervalSince1970: 1_800_000_000))]
        try store.save(notes)
        #expect(store.load() == notes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "nested").path) == ["notes.json"])
        // Meant to be read by a human: dates are spelled out, not counted in seconds.
        #expect(try String(contentsOf: store.file, encoding: .utf8).contains("2027-01-15T08:00:00Z"))
    }

    @Test func theHomeFolderCanBeMovedForAMeasurement() {
        #expect(Files.home(in: [:]).path.hasSuffix("/Library/Application Support/Forcequitter"))
        #expect(Files.home(in: ["FORCEQUITTER_HOME": "/tmp/elsewhere"]).path == "/tmp/elsewhere")
        // A relative path would depend on where the app was started from.
        #expect(Files.home(in: ["FORCEQUITTER_HOME": "elsewhere"]).path.hasSuffix("/Application Support/Forcequitter"))
    }

    @Test func aFileThatCannotBeReadCountsAsNothingStoredAndIsKept() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Store<[Note]>(file: root.appending(path: "notes.json"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: store.file)
        #expect(store.load() == nil)

        try store.save([])
        #expect(store.load() == [])
        #expect(try String(contentsOf: root.appending(path: "notes.json.unreadable"), encoding: .utf8) == "{ not json")
    }
}
