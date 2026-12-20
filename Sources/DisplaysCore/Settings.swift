import ForcequitterKit
import Foundation
import Hardware

/// What the module remembers between launches.
public struct DisplaySettings: Codable, Equatable, Sendable {
    /// Let the Mac's brightness and volume keys act on external displays.
    public var usesKeys = false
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
