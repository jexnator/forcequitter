import Darwin

/// A way to exchange bytes with a display on its control channel (I²C address 0x37).
/// The transports differ by machine; the protocol on top of them does not.
public protocol DisplayBus: Sendable {
    /// Sends a packet. `packet` starts after the source address byte, which the bus supplies.
    func write(_ packet: [UInt8]) -> Bool
    /// Reads the display's answer.
    func read(_ count: Int) -> [UInt8]?
}

/// A setting of a display, as numbered by the VESA monitor control command set.
public enum Control: UInt8, CaseIterable, Sendable {
    case brightness = 0x10
    case contrast = 0x12
    case volume = 0x62
}

/// What a display reports for one setting.
public struct Reading: Equatable, Sendable {
    public let current: Int
    public let maximum: Int

    public init(current: Int, maximum: Int) {
        self.current = current
        self.maximum = maximum
    }
}

/// DDC/CI on top of a bus: builds requests, validates answers, and is patient with displays that
/// are slow, answer with garbage now and then, or check their input less strictly than the standard.
public struct DDC: Sendable {
    /// How a display wants its requests signed. The standard includes the source address; a good
    /// number of displays only answer when it is left out.
    public enum Dialect: Sendable {
        case standard, bare

        var seed: UInt8 { self == .standard ? DDC.destination ^ DDC.source : DDC.destination }
    }

    static let destination: UInt8 = 0x6E
    static let source: UInt8 = 0x51
    static let attempts = 3

    private let bus: any DisplayBus
    public let dialect: Dialect
    /// Displays need time between a request and its answer, and between two requests.
    private let settle: useconds_t

    /// Finds out whether there is a display on the bus that speaks DDC/CI, and in which dialect.
    /// Nil if nothing answers a brightness request, which is the one setting every such display has.
    public init?(probing bus: any DisplayBus) {
        self.init(probing: bus, settle: 50_000)
    }

    init?(probing bus: any DisplayBus, settle: useconds_t) {
        for dialect in [Dialect.standard, .bare] where DDC(bus: bus, dialect: dialect, settle: settle).get(.brightness) != nil {
            self.init(bus: bus, dialect: dialect, settle: settle)
            return
        }
        return nil
    }

    init(bus: any DisplayBus, dialect: Dialect, settle: useconds_t) {
        self.bus = bus
        self.dialect = dialect
        self.settle = settle
    }

    /// Asks for a setting. Nil if the display does not have it or did not answer properly.
    public func get(_ control: Control) -> Reading? {
        let request = Self.sign([0x82, 0x01, control.rawValue], seed: dialect.seed)
        for _ in 0..<Self.attempts {
            guard bus.write(request) else {
                usleep(settle)
                continue
            }
            usleep(settle)
            if let reply = bus.read(11), let reading = Self.parse(reply, for: control) { return reading }
        }
        return nil
    }

    /// Changes a setting. True if the display took the packet; displays do not confirm a change.
    @discardableResult
    public func set(_ control: Control, to value: Int) -> Bool {
        let value = UInt16(clamping: value)
        let request = Self.sign([0x84, 0x03, control.rawValue, UInt8(value >> 8), UInt8(value & 0xFF)], seed: dialect.seed)
        for _ in 0..<Self.attempts {
            if bus.write(request) {
                // The display needs this pause before it listens again.
                usleep(settle)
                return true
            }
            usleep(settle)
        }
        return false
    }

    /// Appends the checksum: every byte of the packet XORed onto the addresses it is sent between.
    static func sign(_ packet: [UInt8], seed: UInt8) -> [UInt8] {
        packet + [packet.reduce(seed, ^)]
    }

    /// Validates an answer to a "get" request. Displays send noise more often than one would think,
    /// so every field is checked before a value is believed.
    static func parse(_ reply: [UInt8], for control: Control) -> Reading? {
        guard reply.count == 11,
              reply[0] == destination, reply[1] == 0x88,
              // Opcode "feature reply", result "no error", and the setting that was asked for.
              reply[2] == 0x02, reply[3] == 0x00, reply[4] == control.rawValue,
              reply.dropLast().reduce(0x50, ^) == reply[10] else { return nil }
        let maximum = Int(reply[6]) << 8 | Int(reply[7]), current = Int(reply[8]) << 8 | Int(reply[9])
        // A maximum of zero is a display that does not really have the setting.
        guard maximum > 0 else { return nil }
        return Reading(current: min(current, maximum), maximum: maximum)
    }
}
