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
    /// How many reads a written value takes to show, as on a controller that carries a write
    /// out a moment after it took it.
    public var lag = 0
    private var pending: [String: (value: SensorValue, reads: Int)] = [:]
    /// Keys that show what was last written to another one, as the speed of a fan follows its target.
    public var echo: [String: String] = [:]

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
            if let waiting = pending[key] {
                if waiting.reads > 1 {
                    pending[key] = (waiting.value, waiting.reads - 1)
                } else {
                    values[key] = waiting.value
                    pending[key] = nil
                }
            }
            return values[key]
        }
    }

    public func refusal(writing bytes: [UInt8], to key: String) -> String? {
        lock.withLock {
            guard let current = values[key] else { return "no such key" }
            guard current.bytes.count == bytes.count else { return "wrong size" }
            guard !locked.contains(key) else { return "controller 0x86" }
            if let left = slow[key], left > 0 {
                slow[key] = left - 1
                return "controller 0x82"
            }
            if !deaf.contains(key) {
                if lag > 0 { pending[key] = (SensorValue(type: current.type, bytes: bytes), lag) } else { values[key] = SensorValue(type: current.type, bytes: bytes) }
            }
            if let follower = echo[key] { values[follower] = values[key] }
            writes.append("\(key)=" + bytes.map { String(format: "%02x", $0) }.joined())
            return nil
        }
    }

    public func number(_ key: String) -> Double? {
        lock.withLock { values[key]?.number }
    }

    public func clearWrites() {
        lock.withLock { writes = [] }
    }
}
