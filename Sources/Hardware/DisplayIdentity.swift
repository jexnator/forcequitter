import CoreGraphics

/// What tells one display from another across reconnects: the numbers its EDID carries.
/// CoreGraphics reports the same three for a connected display.
public struct DisplayIdentity: Hashable, Codable, Sendable {
    public let vendor: UInt32
    public let model: UInt32
    public let serial: UInt32

    public init(vendor: UInt32, model: UInt32, serial: UInt32) {
        self.vendor = vendor
        self.model = model
        self.serial = serial
    }

    public init(display: CGDirectDisplayID) {
        self.init(vendor: CGDisplayVendorNumber(display), model: CGDisplayModelNumber(display), serial: CGDisplaySerialNumber(display))
    }

    /// Reads the identity out of the first block of an EDID. Nil for anything that is not one.
    public init?(edid: [UInt8]) {
        guard edid.count >= 16, Array(edid.prefix(8)) == EDID.header else { return nil }
        // The manufacturer is stored big-endian, product code and serial number little-endian.
        self.init(vendor: UInt32(edid[8]) << 8 | UInt32(edid[9]),
                  model: UInt32(edid[10]) | UInt32(edid[11]) << 8,
                  serial: UInt32(edid[12]) | UInt32(edid[13]) << 8 | UInt32(edid[14]) << 16 | UInt32(edid[15]) << 24)
    }
}

/// The parts of a display's self-description that Forcequitter reads.
public enum EDID {
    static let header: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]

    /// The name the display gives itself, e.g. "MERIDIAN 34W". It sits in one of four descriptor
    /// slots of the first block; nil if the block is incomplete or carries no name.
    public static func name(in edid: [UInt8]) -> String? {
        guard edid.count >= 128, Array(edid.prefix(8)) == header else { return nil }
        for start in stride(from: 54, to: 126, by: 18) {
            // A text descriptor starts with three zero bytes; tag 0xFC marks the product name.
            guard edid[start] == 0, edid[start + 1] == 0, edid[start + 2] == 0, edid[start + 3] == 0xFC else { continue }
            let text = edid[(start + 5)..<(start + 18)].prefix { $0 != 0x0A }
            let name = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        }
        return nil
    }
}
