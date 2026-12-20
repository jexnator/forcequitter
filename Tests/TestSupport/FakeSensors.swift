import Foundation
import Hardware

/// A sensor controller with whatever keys a test gives it.
public final class FakeSensors: SensorControl, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: SensorValue]
    public private(set) var reads = 0
    /// Every write that was taken, in order, as "KEY=hex".
    public private(set) var writes: [String] = []
    /// Keys the controller refuses to take, as it does for anyone but root.
    public var locked: Set<String> = []
    /// Keys that take a value only from the given attempt on, as fans do while macOS lets go.
    public var slow: [String: Int] = [:]
    /// Keys that say yes to a write and keep their old value.
    public var deaf: Set<String> = []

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

    public func write(_ key: String, _ bytes: [UInt8]) -> Bool {
        lock.withLock {
            guard let current = values[key], current.bytes.count == bytes.count, !locked.contains(key) else { return false }
            if let left = slow[key], left > 0 {
                slow[key] = left - 1
                return false
            }
            if !deaf.contains(key) { values[key] = SensorValue(type: current.type, bytes: bytes) }
            writes.append("\(key)=" + bytes.map { String(format: "%02x", $0) }.joined())
            return true
        }
    }

    public func number(_ key: String) -> Double? {
        lock.withLock { values[key]?.number }
    }

    public func clearWrites() {
        lock.withLock { writes = [] }
    }
}
