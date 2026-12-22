import CoreGraphics
import Hardware

public extension Reading {
    /// The scale given to a backlight macOS looks after, which knows no counts of its own. Every
    /// notch of the Mac's keys and every percent falls on a whole number.
    static func backlight(_ level: Double) -> Reading { Reading(current: 0, maximum: 1600).at(level) }

    /// Where it stands between 0 and 1.
    var fraction: Double { Double(current) / Double(maximum) }

    /// The same setting at another place between 0 and 1.
    func at(_ fraction: Double) -> Reading {
        Reading(current: Int((min(max(fraction, 0), 1) * Double(maximum)).rounded()), maximum: maximum)
    }

    /// One press of a key further. A display that counts in coarse steps still answers every press.
    func stepped(up: Bool, fine: Bool = false) -> Reading {
        let next = at(Level.notch(from: fraction, up: up, fine: fine))
        return next == self ? Reading(current: min(max(current + (up ? 1 : -1), 0), maximum), maximum: maximum) : next
    }
}

/// Where a display stands between as dark as it gets and fully bright: its own brightness, and
/// the shade that takes over where that ends. One key and one slider travel the whole range.
public struct Level: Equatable, Sendable {
    /// The display's own brightness. Nil for a display that can only be shaded.
    public var brightness: Reading?
    /// How much of the picture the shade takes away, 0 (none) up to `Level.deepest`.
    public var shade: Double

    /// A fully black picture would lock the user out of their own screen.
    public static let deepest = 0.9
    /// Presses from one end of a range to the other, as on the Mac's own keys.
    public static let steps = 16
    /// Where on a slider the display's own brightness ends and the shade begins.
    public static let depth = 0.2
    /// How far a slider rests to either side of that place, so that nobody slips into the shade
    /// without meaning to.
    private static let rest = 0.015

    public init(brightness: Reading?, shade: Double = 0) {
        self.brightness = brightness
        self.shade = shade
    }

    /// Its light between 0 and 1: its own brightness, or what the shade leaves of a display that
    /// has none to set.
    public var light: Double { brightness?.fraction ?? 1 - shade / Self.deepest }

    /// The same display with another light. The shade over a display with a brightness of its own stays.
    public func lit(_ light: Double) -> Level {
        guard let brightness else { return Level(brightness: nil, shade: Self.visible((1 - min(max(light, 0), 1)) * Self.deepest)) }
        return Level(brightness: brightness.at(light), shade: shade)
    }

    /// The place on a slider between 0 and 1.
    public var position: Double {
        guard let brightness else { return light }
        if shade > 0 { return (Self.depth - Self.rest) * (1 - shade / Self.deepest) }
        return brightness.current == 0 ? Self.depth : Self.depth + Self.rest + brightness.fraction * (1 - Self.depth - Self.rest)
    }

    /// Where a slider at a place between 0 and 1 puts the display.
    public func moved(to position: Double) -> Level {
        guard let brightness else { return lit(position) }
        let low = Self.depth - Self.rest, high = Self.depth + Self.rest
        return Level(brightness: brightness.at((position - high) / (1 - high)),
                     shade: position < low ? Self.visible(Self.deepest * (1 - max(position, 0) / low)) : 0)
    }

    /// One press of a brightness key: through the display's own range first, then into the shade.
    /// - Parameter fine: A quarter step, as with ⌥⇧ on the Mac's own keys.
    public func stepped(up: Bool, fine: Bool = false) -> Level {
        if let brightness, up ? shade == 0 : brightness.current > 0 {
            return Level(brightness: brightness.stepped(up: up, fine: fine), shade: shade)
        }
        return Level(brightness: brightness, shade: Self.visible(Self.notch(from: shade / Self.deepest, up: !up, fine: fine) * Self.deepest))
    }

    /// How far one press of a key goes, between 0 and 1.
    public static func stride(up: Bool, fine: Bool) -> Double {
        (up ? 1 : -1) / Double(steps * (fine ? 4 : 1))
    }

    /// The next of the Mac's sixteen notches that is at least half a step away, so that a press
    /// from between two of them never goes unnoticed.
    static func notch(from value: Double, up: Bool, fine: Bool) -> Double {
        let notches = Double(steps * (fine ? 4 : 1)), place = value * notches
        return min(max((up ? (place + 0.5).rounded(.up) : (place - 0.5).rounded(.down)) / notches, 0), 1)
    }

    /// Rounding must not leave a shade nobody can see or get rid of.
    private static func visible(_ shade: Double) -> Double { shade < 0.005 ? 0 : shade }
}

/// Moves displays together and keeps the distance between them. One that has reached an end waits
/// there and remembers how far past it it would be, so that after a dark evening every display is
/// back where it was.
public struct Convoy: Sendable {
    private var places: [CGDirectDisplayID: Double] = [:]

    public init() {}

    /// Moves one of the displays by the way all of them go, between -1 and 1.
    public mutating func move(_ display: CGDirectDisplayID, from level: Level, by way: Double) -> Level {
        // A display counts in steps of its own, so what it shows is only close to its place. If it
        // is not even that, somebody else moved it meanwhile, and what was remembered is void.
        let grain = level.brightness.map { 0.5 / Double($0.maximum) + 0.001 } ?? 0.01
        let known = places[display].flatMap { abs(min(max($0, 0), 1) - level.light) <= grain ? $0 : nil }
        let place = (known ?? level.light) + way
        places[display] = place
        return level.lit(place)
    }

    /// Somebody put this one display where it is now.
    public mutating func forget(_ display: CGDirectDisplayID) {
        places[display] = nil
    }

    /// A movement is over. What was pushed past the top stays at the top: whoever goes on turning
    /// up once one display is at its end wants the others to catch up.
    public mutating func settle() {
        places = places.mapValues { min($0, 1) }
    }
}
