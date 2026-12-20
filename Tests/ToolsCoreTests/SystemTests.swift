import Foundation
import Hardware
import Testing
@testable import ToolsCore

/// Looks at the real Mac without changing anything on it that outlasts the test.
/// Opt-in: `make test-system`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FORCEQUITTER_SYSTEM_TESTS"] != nil))
struct ToolsSystemTests {
    private func assertions() -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "assertions"]
        process.standardOutput = pipe
        try? process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    @Test func macOSListsTheAssertionWhileItIsHeldAndNotAfterwards() {
        let awake = Awake()
        #expect(awake.hold(display: false) && awake.isHeld)
        #expect(assertions().contains("Forcequitter keeps this Mac awake"))
        // Asking again replaces the assertion instead of stacking a second one.
        #expect(awake.hold(display: true))
        #expect(assertions().components(separatedBy: "Forcequitter keeps this Mac awake").count == 2)
        awake.release()
        #expect(!awake.isHeld && !assertions().contains("Forcequitter keeps this Mac awake"))
    }

    @Test func theMicrophoneOfThisMacCanBeReadAndTheLockWouldHaveSomethingToHold() {
        let microphones = SystemMicrophones()
        let device = microphones.current
        print("microphone: device \(device.map(String.init) ?? "none"), silent \(device.map(microphones.isSilent).map(String.init) ?? "-")")
        // Listening for changes and letting go again leaves nothing behind.
        var calls = 0
        let end = microphones.watch { calls += 1 }
        end()
        #expect(calls == 0)
    }

    @Test func whatThisMacOffersIsReported() {
        print("bluetooth switch: available \(Bluetooth.isAvailable), on \(Bluetooth.isOn.map(String.init) ?? "unknown")")
        print("removable volumes: \(Volume.removable().map(\.name))")
        print("power switches: \(PowerSettings.current().map { "\($0.key.rawValue) \($0.value.map { "\($0.key.rawValue)=\($0.value)" }.sorted())" }.sorted())")
        #expect(!PowerSettings.current().isEmpty)
    }
}
