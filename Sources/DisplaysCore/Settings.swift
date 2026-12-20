import ForcequitterKit
import Foundation
import Hardware

/// What the module remembers between launches.
public struct DisplaySettings: Codable, Equatable, Sendable {
    /// Let the Mac's brightness and volume keys act on external displays.
    public var usesKeys = false
    /// One press of a brightness key moves every display, not only the one under the pointer.
    /// Optional in the file, so that settings written before it existed still load.
    public var movesTogether: Bool?
    /// The shade per display, keyed by what tells one display from another.
    public var shades: [String: Double] = [:]

    public init() {}

    public func shade(for identity: DisplayIdentity) -> Double {
        shades[Self.key(identity)] ?? 0
    }

    public mutating func setShade(_ amount: Double, for identity: DisplayIdentity) {
        shades[Self.key(identity)] = amount > 0.0005 ? min(amount, Level.deepest) : nil
    }

    private static func key(_ identity: DisplayIdentity) -> String {
        "\(identity.vendor)-\(identity.model)-\(identity.serial)"
    }
}
