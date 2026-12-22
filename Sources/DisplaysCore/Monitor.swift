import CoreGraphics
import Hardware

/// How a display can be controlled, from best to simplest. Found out per display by asking it,
/// so a display nobody has heard of gets the best way that works for it.
public enum Reach: Equatable, Sendable {
    /// macOS sets the brightness itself: the built-in panel and Apple's own displays.
    case native
    /// The display answers on its control channel.
    case channel
    /// Nothing answers (an older display, an adapter, a television, a virtual display).
    /// What is left is a shade over the picture.
    case shade
}

/// What CoreGraphics knows about a connected display.
public struct Screen: Equatable, Sendable {
    public let id: CGDirectDisplayID
    public let identity: DisplayIdentity
    public let isBuiltin: Bool
    public let isMain: Bool
    /// Size of the current mode in pixels.
    public let width: Int
    public let height: Int
    /// How far right it stands, in the arrangement of System Settings.
    public let x: Int
    /// macOS sets the backlight of this display itself.
    public let isNative: Bool

    public init(id: CGDirectDisplayID, identity: DisplayIdentity, isBuiltin: Bool = false, isMain: Bool = false,
                width: Int = 0, height: Int = 0, x: Int = 0, isNative: Bool = false) {
        self.id = id
        self.identity = identity
        self.isBuiltin = isBuiltin
        self.isMain = isMain
        self.width = width
        self.height = height
        self.x = x
        self.isNative = isNative
    }

    /// The displays that currently show something.
    public static func connected() -> [Screen] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32), count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { id in
            Screen(id: id, identity: DisplayIdentity(display: id), isBuiltin: CGDisplayIsBuiltin(id) != 0, isMain: id == CGMainDisplayID(),
                   width: CGDisplayPixelsWide(id), height: CGDisplayPixelsHigh(id), x: Int(CGDisplayBounds(id).minX), isNative: NativeBrightness.isAvailable(for: id))
        }
    }
}

/// A connected display together with the way it can be controlled.
public struct Monitor: Identifiable, Equatable, Sendable {
    public let screen: Screen
    public var reach: Reach
    /// What the display reported for the settings it has. For one that macOS looks after, that is
    /// its backlight. Empty for a display that can only be shaded.
    public var readings: [Control: Reading]
    /// The name the display gives itself, if it could be read.
    public var name: String?

    public var id: CGDirectDisplayID { screen.id }

    public init(screen: Screen, reach: Reach, readings: [Control: Reading] = [:], name: String? = nil) {
        self.screen = screen
        self.reach = reach
        self.readings = readings
        self.name = name
    }
}
