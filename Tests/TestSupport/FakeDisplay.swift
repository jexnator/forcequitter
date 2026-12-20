import Foundation
import Hardware

/// A display on the other end of the wire, with the habits real ones have.
public final class FakeDisplay: DisplayBus, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UInt8: (current: Int, maximum: Int)]
    private var pending: [UInt8]?
    /// The only request signature this display accepts.
    public var dialect = DDC.Dialect.standard
    /// Answers that are noise before a proper one comes.
    public var noise = 0
    /// Writes that fail before one goes through.
    public var deaf = 0
    /// Holds a new value back until it is signalled: a display that takes its time over a write.
    public var gate: DispatchSemaphore? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
    private var held: DispatchSemaphore?
    public private(set) var written: [(control: UInt8, value: Int)] = []

    public init(_ values: [Control: (Int, Int)]) {
        self.values = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, (current: $0.value.0, maximum: $0.value.1)) })
    }

    public func value(_ control: Control) -> Int? {
        lock.withLock { values[control.rawValue]?.current }
    }

    public func write(_ packet: [UInt8]) -> Bool {
        if packet.count == 6, packet[0] == 0x84, let gate { gate.wait() }
        return lock.withLock {
            guard deaf == 0 else {
                deaf -= 1
                return false
            }
            // A display drops what is not signed the way it expects, and stays silent.
            guard let checksum = packet.last, packet.dropLast().reduce(dialect == .standard ? 0x6E ^ 0x51 : 0x6E, ^) == checksum else {
                pending = nil
                return true
            }
            if packet.count == 4, packet[0] == 0x82, packet[1] == 0x01 {
                let control = packet[2]
                let known = values[control]
                var reply: [UInt8] = [0x6E, 0x88, 0x02, known == nil ? 0x01 : 0x00, control, 0x00,
                                      UInt8((known?.maximum ?? 0) >> 8), UInt8((known?.maximum ?? 0) & 0xFF),
                                      UInt8((known?.current ?? 0) >> 8), UInt8((known?.current ?? 0) & 0xFF)]
                reply.append(reply.reduce(0x50, ^))
                pending = reply
            } else if packet.count == 6, packet[0] == 0x84, packet[1] == 0x03 {
                let value = Int(packet[3]) << 8 | Int(packet[4])
                written.append((packet[2], value))
                if let known = values[packet[2]] { values[packet[2]] = (min(value, known.maximum), known.maximum) }
            }
            return true
        }
    }

    public func read(_ count: Int) -> [UInt8]? {
        lock.withLock {
            if noise > 0 {
                noise -= 1
                return [UInt8](repeating: 0xFF, count: count)
            }
            defer { pending = nil }
            return pending ?? [UInt8](repeating: 0, count: count)
        }
    }
}
