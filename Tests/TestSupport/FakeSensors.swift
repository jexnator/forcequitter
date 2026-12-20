import Foundation
import Hardware

/// A sensor controller with whatever keys a test gives it.
public final class FakeSensors: SensorBus, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: SensorValue]
    public private(set) var reads = 0

    public init(_ values: [String: SensorValue]) {
        self.values = values
    }

    /// A temperature or a speed the way Apple silicon reports it.
    public static func float(_ value: Float) -> SensorValue {
        SensorValue(type: "flt ", bytes: withUnsafeBytes(of: value) { Array($0) })
    }

    /// A temperature the way Intel Macs report it: signed, eight bits of fraction, big-endian.
    public static func fixed(_ value: Double) -> SensorValue {
        let raw = UInt16(bitPattern: Int16(value * 256))
        return SensorValue(type: "sp78", bytes: [UInt8(raw >> 8), UInt8(raw & 0xFF)])
    }

    public func set(_ key: String, _ value: SensorValue) {
        lock.withLock { values[key] = value }
    }

    public func keys() -> [String] {
        lock.withLock { values.keys.sorted() }
    }

    public func read(_ key: String) -> SensorValue? {
        lock.withLock {
            reads += 1
            return values[key]
        }
    }
}
