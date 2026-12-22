import Foundation
import IOKit

/// One value read from the system management controller.
public struct SensorValue: Equatable, Sendable {
    /// The controller's name for the encoding, e.g. "flt " or "sp78".
    public let type: String
    public let bytes: [UInt8]

    public init(type: String, bytes: [UInt8]) {
        self.type = type
        self.bytes = bytes
    }

    /// The value as a number, for the encodings sensors use. Nil for anything else.
    public var number: Double? {
        switch type {
        case "flt ":
            guard bytes.count == 4 else { return nil }
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float32.self) })
        // Fixed point, big-endian: sp78 has eight fraction bits and a sign, fpe2 has two.
        case "sp78":
            guard bytes.count == 2 else { return nil }
            return Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        case "fpe2":
            guard bytes.count == 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case "ui8 ", "ui16", "ui32":
            return Double(bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        default:
            return nil
        }
    }
}

/// Where sensor values come from. The controller's keys are four letters each; which ones exist
/// and what they mean differs from Mac to Mac and is written down nowhere, so nothing built on
/// top of this assumes a key is there.
public protocol SensorBus: Sendable {
    /// Every key the controller has. Read once; it does not change while the Mac runs.
    func keys() -> [String]
    func read(_ key: String) -> SensorValue?
}

/// A controller that also takes values. Only root gets a write through, and only the helper
/// ever asks: each caller writes the handful of keys it knows and checks every write by reading
/// the key back.
public protocol SensorControl: SensorBus {
    /// Writes a value. Nil if the controller took it; otherwise what stood in the way, in a few
    /// words that help to tell one Mac's refusal from another's.
    func refusal(writing bytes: [UInt8], to key: String) -> String?
}

public extension SensorControl {
    /// False if the controller did not take the value: no such key, wrong size, not root.
    func write(_ key: String, _ bytes: [UInt8]) -> Bool {
        refusal(writing: bytes, to: key) == nil
    }

    /// Writes a value and waits until the controller shows it. The controller takes a value at
    /// once and carries it out a moment later (a tenth to a quarter of a second on the Macs
    /// measured), so reading back straight away shows the old one.
    /// - Parameters:
    ///   - pause: Waits between looks. Up to a second in all.
    ///   - isSet: Whether what reads back is what was asked for.
    /// - Returns: Nil once it reads back; otherwise what stood in the way.
    func commit(_ bytes: [UInt8], to key: String, pause: (TimeInterval) -> Void, isSet: (SensorValue) -> Bool) -> String? {
        if let refusal = refusal(writing: bytes, to: key) { return refusal }
        for look in 0...20 {
            if let value = read(key), isSet(value) { return nil }
            if look < 20 { pause(0.05) }
        }
        let now = read(key).map { $0.number.map { String(Int($0)) } ?? $0.bytes.map { String(format: "%02x", $0) }.joined() } ?? "nothing"
        return "taken, but still reads back \(now) a second later"
    }
}

public extension SensorValue {
    /// The bytes of a number in one of the encodings speeds use. Nil for any other encoding.
    static func encode(_ number: Double, as type: String) -> [UInt8]? {
        switch type {
        case "flt ":
            return withUnsafeBytes(of: Float32(number)) { Array($0) }
        case "fpe2":
            guard (0..<16384).contains(number) else { return nil }
            let raw = UInt16(number * 4)
            return [UInt8(raw >> 8), UInt8(raw & 0xFF)]
        case "ui8 ":
            return (0...255).contains(number) ? [UInt8(number)] : nil
        default:
            return nil
        }
    }
}

/// The system management controller of this Mac. Any user may read it; writing takes root.
public final class SystemSensors: SensorControl, @unchecked Sendable {
    /// The controller's request block. Its layout is fixed by the driver: eighty bytes.
    private struct Request {
        var key: UInt32 = 0
        var version: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
        var limits: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
        var size: UInt32 = 0
        var type: UInt32 = 0
        var attributes: UInt8 = 0
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var index: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }

    private enum Command {
        static let read: UInt8 = 5, write: UInt8 = 6, key: UInt8 = 8, describe: UInt8 = 9
    }

    private let connection: io_connect_t
    private let lock = NSLock()
    /// Encoding and size per key, which never change and save half of the calls.
    private var layouts: [String: (type: UInt32, size: UInt32)] = [:]

    /// Nil on a Mac whose controller cannot be opened, e.g. a virtual machine.
    public init?() {
        guard MemoryLayout<Request>.stride == 80 else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
        self.connection = connection
    }

    deinit {
        IOServiceClose(connection)
    }

    public func keys() -> [String] {
        guard let count = read("#KEY")?.number else { return [] }
        return (0..<UInt32(count)).compactMap { index in
            var request = Request()
            request.command = Command.key
            request.index = index
            return call(request).map { Self.text($0.key) }
        }
    }

    public func read(_ key: String) -> SensorValue? {
        guard let layout = layout(of: key) else { return nil }
        var request = Request()
        request.key = Self.code(key)
        request.size = layout.size
        request.command = Command.read
        guard let answer = call(request) else { return nil }
        let bytes = withUnsafeBytes(of: answer.bytes) { Array($0.prefix(Int(layout.size))) }
        return SensorValue(type: Self.text(layout.type), bytes: bytes)
    }

    public func refusal(writing bytes: [UInt8], to key: String) -> String? {
        // The controller is told the size it already has for the key, never a size of ours.
        guard let layout = layout(of: key) else { return "no such key" }
        guard bytes.count == Int(layout.size) else { return "wrong size" }
        var input = Request(), output = Request(), size = MemoryLayout<Request>.stride
        input.key = Self.code(key)
        input.size = layout.size
        input.command = Command.write
        withUnsafeMutableBytes(of: &input.bytes) { $0.copyBytes(from: bytes) }
        let result = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<Request>.stride, &output, &size)
        // The system refuses before the controller is asked, e.g. for anyone but root.
        guard result == kIOReturnSuccess else { return String(format: "system 0x%08x", UInt32(bitPattern: result)) }
        return output.result == 0 ? nil : String(format: "controller 0x%02x", output.result)
    }

    /// Encoding and size of a key. Nil for a key the controller does not have.
    private func layout(of key: String) -> (type: UInt32, size: UInt32)? {
        guard key.utf8.count == 4 else { return nil }
        if let known = lock.withLock({ layouts[key] }) { return known }
        var request = Request()
        request.key = Self.code(key)
        request.command = Command.describe
        guard let answer = call(request), (1...32).contains(answer.size) else { return nil }
        lock.withLock { layouts[key] = (answer.type, answer.size) }
        return (answer.type, answer.size)
    }

    private static func code(_ key: String) -> UInt32 {
        key.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    private func call(_ request: Request) -> Request? {
        var input = request, output = Request(), size = MemoryLayout<Request>.stride
        // Selector 2 is the one call the driver offers to ordinary processes.
        guard IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<Request>.stride, &output, &size) == kIOReturnSuccess,
              output.result == 0 else { return nil }
        return output
    }

    private static func text(_ code: UInt32) -> String {
        String(decoding: [UInt8(code >> 24), UInt8(code >> 16 & 0xFF), UInt8(code >> 8 & 0xFF), UInt8(code & 0xFF)], as: UTF8.self)
    }
}

/// A fan as the controller reports it.
public struct Fan: Equatable, Sendable {
    public let speed: Double
    public let minimum: Double
    public let maximum: Double
    /// Somebody other than macOS decides on its speed.
    public let isHeld: Bool

    public init(speed: Double, minimum: Double, maximum: Double, isHeld: Bool = false) {
        self.speed = speed
        self.minimum = minimum
        self.maximum = maximum
        self.isHeld = isHeld
    }
}

/// Temperatures in degrees Celsius, the hottest sensor of each kind.
public struct Temperatures: Equatable, Sendable {
    public var processor: Double?
    public var graphics: Double?
    public var battery: Double?
    public var storage: Double?

    public init(processor: Double? = nil, graphics: Double? = nil, battery: Double? = nil, storage: Double? = nil) {
        self.processor = processor
        self.graphics = graphics
        self.battery = battery
        self.storage = storage
    }

    public var isEmpty: Bool { processor == nil && graphics == nil && battery == nil && storage == nil }
}

/// Finds out which temperature sensors and fans a Mac has, and reads them.
///
/// Nothing here knows a model. The sensors are found by the first letters of their keys, which
/// say what they sit on. A part that is powered down answers with zero or with nonsense, so every
/// single reading is checked, and the part has no temperature until it wakes up. A Mac that names
/// its sensors differently simply has fewer readings, or none.
public struct Thermometer: Sendable {
    private let bus: any SensorBus
    private let processor: [String], graphics: [String], battery: [String], storage: [String]
    public let fanCount: Int

    /// Looks at every key once. Takes a few dozen milliseconds on a Mac with thousands of keys.
    public init(bus: any SensorBus) {
        self.bus = bus
        // Apple silicon names processor cores Tp (performance) and Te (efficiency), Intel Macs TC.
        // Graphics are Tg or TG, the battery TB, storage TH.
        // Whether a sensor answers sensibly right now says nothing: the graphics processor sleeps
        // while the display is off. What counts is that the key holds a number.
        func sensors(_ prefixes: [String], in keys: [String]) -> [String] {
            Array(keys.filter { key in prefixes.contains { key.hasPrefix($0) } && bus.read(key)?.number != nil }.prefix(48))
        }
        let keys = bus.keys().filter { $0.hasPrefix("T") }
        processor = sensors(["Tp", "Te", "TC"], in: keys)
        graphics = sensors(["Tg", "TG"], in: keys)
        battery = sensors(["TB"], in: keys)
        storage = sensors(["TH"], in: keys)
        fanCount = min(Int(bus.read("FNum")?.number ?? 0), 8)
    }

    public var hasSensors: Bool { !(processor + graphics + battery + storage).isEmpty }

    /// - Parameter processorOnly: Reads the sensors of the processor and leaves the others
    ///   alone: every sensor is a call of its own, and a Mac has dozens of them.
    public func temperatures(processorOnly: Bool = false) -> Temperatures {
        func hottest(_ keys: [String]) -> Double? {
            keys.compactMap { bus.read($0)?.number }.filter(Self.isBelievable).max()
        }
        guard !processorOnly else { return Temperatures(processor: hottest(processor)) }
        return Temperatures(processor: hottest(processor), graphics: hottest(graphics), battery: hottest(battery), storage: hottest(storage))
    }

    public func fans() -> [Fan] {
        (0..<fanCount).compactMap { index in
            guard let speed = bus.read("F\(index)Ac")?.number else { return nil }
            return Fan(speed: max(speed, 0), minimum: bus.read("F\(index)Mn")?.number ?? 0, maximum: bus.read("F\(index)Mx")?.number ?? 0,
                       isHeld: bus.read("F\(index)Md")?.number == 1)
        }
    }

    /// Sensors that are not populated or whose part is asleep answer with zero, with a few
    /// degrees, with minus values or with nonsense. No part of a running Mac is colder than this.
    private static func isBelievable(_ value: Double) -> Bool {
        value > 10 && value < 130
    }
}
