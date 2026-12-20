import CoreGraphics
import Foundation
import Testing
@testable import Hardware

/// Talks to the displays that are really connected. Opt-in, because the result depends on the desk
/// it runs at: `make test-hardware`. Reading is harmless; the test that writes dips the brightness
/// by a few steps for a moment and needs `FORCEQUITTER_HARDWARE_WRITES` on top.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FORCEQUITTER_HARDWARE_TESTS"] != nil))
struct RealDisplayTests {
    private func channels() throws -> [(ddc: DDC, identity: DisplayIdentity?)] {
        let found = DisplayBuses.connected()
        try #require(!found.isEmpty, "No external display with a control channel is connected.")
        return found.compactMap { entry in DDC(probing: entry.bus).map { ($0, entry.identity) } }
    }

    @Test func aConnectedDisplayAnswersAndSaysWhoItIs() throws {
        let channels = try channels()
        try #require(!channels.isEmpty, "A control channel was found, but nothing on it speaks DDC/CI.")
        var online = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetOnlineDisplayList(16, &online, &count)
        let known = Set(online.prefix(Int(count)).map(DisplayIdentity.init(display:)))
        for channel in channels {
            let brightness = try #require(channel.ddc.get(.brightness))
            #expect((0...brightness.maximum).contains(brightness.current))
            // The identity read over the wire has to be one CoreGraphics knows, or the channel
            // could not be told which display it belongs to.
            let identity = try #require(channel.identity, "The display did not hand out its EDID.")
            #expect(known.contains(identity))
            let others = [Control.contrast, .volume].map { "\($0) \(channel.ddc.get($0).map { "\($0.current)/\($0.maximum)" } ?? "none")" }
            print("display \(identity.vendor)-\(identity.model): \(channel.ddc.dialect) dialect, brightness \(brightness.current)/\(brightness.maximum), " + others.joined(separator: ", "))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FORCEQUITTER_HARDWARE_WRITES"] != nil))
    func aChangeOfBrightnessArrivesAndIsPutBack() throws {
        for channel in try channels() {
            let before = try #require(channel.ddc.get(.brightness))
            let step = max(before.maximum / 20, 1)
            let dipped = before.current >= step ? before.current - step : before.current + step
            #expect(channel.ddc.set(.brightness, to: dipped))
            #expect(channel.ddc.get(.brightness)?.current == dipped)
            #expect(channel.ddc.set(.brightness, to: before.current))
            #expect(channel.ddc.get(.brightness)?.current == before.current)
        }
    }
}
