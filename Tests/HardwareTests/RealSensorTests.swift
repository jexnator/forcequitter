import Foundation
import Testing
@testable import Hardware

/// Reads the sensors of the Mac the tests run on. Opt-in, because not every Mac has them: `make test-hardware`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FORCEQUITTER_HARDWARE_TESTS"] != nil))
struct RealSensorTests {
    @Test func thisMacHandsOutTemperaturesAndFanSpeedsToAnyUser() throws {
        let bus = try #require(SystemSensors(), "This Mac has no sensor controller that can be opened.")
        let started = Date()
        let thermometer = Thermometer(bus: bus)
        let discovery = Date().timeIntervalSince(started)
        let temperatures = thermometer.temperatures(), fans = thermometer.fans()
        print("sensors: found in \(Int(discovery * 1000)) ms, processor \(temperatures.processor.map { String(format: "%.1f", $0) } ?? "-") °C, "
            + "graphics \(temperatures.graphics.map { String(format: "%.1f", $0) } ?? "-"), battery \(temperatures.battery.map { String(format: "%.1f", $0) } ?? "-"), "
            + "storage \(temperatures.storage.map { String(format: "%.1f", $0) } ?? "-"), fans \(fans.map { "\(Int($0.speed)) of \(Int($0.minimum))-\(Int($0.maximum))" })")
        #expect(thermometer.hasSensors)
        let processor = try #require(temperatures.processor)
        #expect((10...110).contains(processor))
        #expect(fans.count == thermometer.fanCount && fans.allSatisfy { $0.speed >= 0 && $0.maximum >= $0.minimum })
        // A reading is a handful of calls, not another search.
        let again = Date()
        _ = thermometer.temperatures()
        #expect(Date().timeIntervalSince(again) < 0.05)
    }
}
