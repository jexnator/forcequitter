import CoreGraphics
import Hardware

/// The Mac's brightness and volume keys.
public enum MediaKey: Sendable {
    case brightnessUp, brightnessDown, volumeUp, volumeDown, mute
}

/// Where a display stands between fully dimmed and fully bright. Below zero brightness the shade
/// takes over, so one key travels the whole range in equal steps.
public struct Level: Equatable, Sendable {
    /// The display's own brightness, 0 up to `maximum`. Zero and unused for a display that can only be shaded.
    public var brightness: Int
    public var maximum: Int
    /// How much of the picture the shade takes away, 0 (none) up to `Level.deepest`.
    public var shade: Double

    /// A fully black picture would lock the user out of their own screen.
    public static let deepest = 0.9
    /// Presses from one end of a range to the other, as on the Mac's own keys.
    public static let steps = 16

    public init(brightness: Int, maximum: Int, shade: Double) {
        self.brightness = brightness
        self.maximum = maximum
        self.shade = shade
    }

    /// One press of a brightness key.
    /// - Parameter fine: A quarter step, as with ⌥⇧ on the Mac's own keys.
    public func stepped(up: Bool, fine: Bool = false) -> Level {
        var level = self
        let divisor = Double(Self.steps * (fine ? 4 : 1))
        let shadeStep = Self.deepest / divisor
        let brightnessStep = max(Int((Double(maximum) / divisor).rounded()), 1)
        if up {
            if shade > 0.0005 {
                level.shade = max(shade - shadeStep, 0)
            } else {
                level.brightness = min(brightness + brightnessStep, maximum)
            }
        } else if brightness > 0 {
            level.brightness = max(brightness - brightnessStep, 0)
        } else {
            level.shade = min(shade + shadeStep, Self.deepest)
        }
        // Rounding must not leave a shade nobody can see or get rid of.
        if level.shade < 0.0005 { level.shade = 0 }
        return level
    }
}

/// Decides what a key press acts on.
public enum KeyRouting {
    /// A brightness key acts on the display under the pointer, unless macOS handles that one itself.
    /// Nil means: let the key pass.
    public static func brightnessTarget(under pointer: CGDirectDisplayID?, in monitors: [Monitor]) -> Monitor? {
        monitors.first { $0.id == pointer && $0.reach != .native }
    }

    /// What one press of a brightness key acts on.
    public struct BrightnessRoute: Equatable, Sendable {
        /// The displays Forcequitter steps itself.
        public let targets: [Monitor]
        /// The key also travels on to macOS, which steps the displays it looks after.
        public let passesOn: Bool
    }

    /// - Parameter together: One press moves every display, wherever the pointer is. The key is
    ///   then handed on as well, so that the Mac's own panel takes the same step from macOS.
    /// - Returns: Nil if the key is none of Forcequitter's business and simply passes.
    public static func brightness(under pointer: CGDirectDisplayID?, in monitors: [Monitor], together: Bool) -> BrightnessRoute? {
        guard together else {
            return brightnessTarget(under: pointer, in: monitors).map { BrightnessRoute(targets: [$0], passesOn: false) }
        }
        let own = monitors.filter { $0.reach != .native }
        return own.isEmpty ? nil : BrightnessRoute(targets: own, passesOn: own.count < monitors.count)
    }

    /// A volume key acts on a display only if the sound goes there and macOS cannot set its volume.
    /// - Parameter output: Name of the device the sound goes to, or nil if macOS can set its volume.
    public static func volumeTarget(for output: String?, in monitors: [Monitor]) -> Monitor? {
        guard let output else { return nil }
        let candidates = monitors.filter { $0.reach == .channel && $0.readings[.volume] != nil }
        if let named = candidates.first(where: { monitor in monitor.name.map { output.localizedCaseInsensitiveContains($0) } == true }) { return named }
        // The names do not always agree; a single candidate is still unmistakable.
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// One press of a volume key on a scale from 0 to `maximum`.
    public static func volume(from current: Int, maximum: Int, up: Bool, fine: Bool = false) -> Int {
        let step = max(Int((Double(maximum) / Double(Level.steps * (fine ? 4 : 1))).rounded()), 1)
        return min(max(current + (up ? step : -step), 0), maximum)
    }
}
