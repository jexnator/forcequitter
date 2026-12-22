import Foundation
import Hardware

/// How hard macOS is pressed for memory, as the kernel itself rates it.
public enum Pressure: Int, Sendable {
    case normal = 1, warning = 2, critical = 4
}

/// One look at the machine.
public struct Snapshot: Equatable, Sendable {
    /// Load per logical core between 0 and 1, in the kernel's order.
    public var cores: [Double] = []
    /// True for the cores of the slower kind, in the same order. All false on a Mac that has one kind.
    public var isSlower: [Bool] = []
    /// What the system calls the two kinds, the faster one first. Empty on a Mac that has one kind.
    public var coreKinds: [String] = []
    public var memoryUsed: UInt64 = 0
    public var memoryTotal: UInt64 = 0
    public var pressure = Pressure.normal
    public var swapUsed: UInt64 = 0
    /// Load of the graphics processor between 0 and 1. Nil if the Mac does not say.
    public var graphics: Double?
    public var temperatures = Temperatures()
    /// The kernel's own verdict on heat, which every Mac has.
    public var thermalState = ProcessInfo.ThermalState.nominal
    public var fans: [Fan] = []
    /// Bytes per second.
    public var received: Double = 0
    public var sent: Double = 0
    /// When the look was taken, in seconds since the Mac started. Zero for a look that was made up.
    public var at: TimeInterval = 0

    public init() {}

    /// Load across all cores between 0 and 1.
    public var load: Double {
        cores.isEmpty ? 0 : cores.reduce(0, +) / Double(cores.count)
    }
}

public extension Snapshot {
    /// Whether this look differs from the one the menu bar shows by more than a glance would
    /// notice. Every change of a menu bar item is drawn again by macOS for the menu bar of every
    /// display, which costs far more than the look itself: a reading that merely trembles is
    /// not worth that, one that moves is.
    func isNews(after shown: Snapshot) -> Bool {
        func moved(_ rate: Double, _ before: Double) -> Bool {
            // Traffic counts once it is more than a trickle and half as much again, up or down.
            let high = max(rate, before), low = min(rate, before)
            return high >= 20_000 && high >= low * 1.5
        }
        func crossed(_ value: Double, _ before: Double, _ line: Double) -> Bool {
            (value >= line) != (before >= line)
        }
        let heat = temperatures.processor, heatBefore = shown.temperatures.processor
        return abs(load - shown.load) >= 0.04 || crossed(load, shown.load, 0.9)
            || abs(Double(memoryUsed) - Double(shown.memoryUsed)) >= 150 * 1_048_576 || pressure != shown.pressure
            || (heat == nil) != (heatBefore == nil) || abs((heat ?? 0) - (heatBefore ?? 0)) >= 2 || crossed(heat ?? 0, heatBefore ?? 0, 90)
            || thermalState != shown.thermalState || moved(received, shown.received)
    }
}

/// Calms the readings for the eye.
///
/// A load is a difference between two looks, so each value is true for its stretch of time and
/// still jumps from one to the next: half a second of work in one core is a tall bar that is gone
/// again two seconds later. Shown as they come, such values make a display nervous without
/// telling more. Every new value is therefore taken over by a share that grows with the time it
/// stands for. Two seconds weigh about three fifths, so a load that lasts is shown in full within
/// three looks. A look that comes right after another, as when the panel is opened between two
/// ticks, measured almost no time, is mostly noise, and counts for almost nothing.
public struct Calm: Sendable {
    /// Seconds after which a change has arrived to about two thirds.
    public static let settling: TimeInterval = 2.2

    private var shown: Snapshot?

    public init() {}

    /// What to show for a look, given what was shown before it.
    public mutating func take(_ look: Snapshot) -> Snapshot {
        var next = look
        // The first look, or one without a time of its own, is shown as it is.
        if let shown, look.at > shown.at {
            let share = 1 - exp(-(look.at - shown.at) / Self.settling)
            func blend(_ before: Double, _ now: Double) -> Double { before + (now - before) * share }
            func blend(_ before: Double?, _ now: Double?) -> Double? {
                guard let before, let now else { return now }
                return blend(before, now)
            }
            // A core that was not there before has nothing to be blended with.
            if shown.cores.count == look.cores.count { next.cores = zip(shown.cores, look.cores).map(blend) }
            next.graphics = blend(shown.graphics, look.graphics)
            next.temperatures.processor = blend(shown.temperatures.processor, look.temperatures.processor)
            next.temperatures.graphics = blend(shown.temperatures.graphics, look.temperatures.graphics)
            next.received = blend(shown.received, look.received)
            next.sent = blend(shown.sent, look.sent)
        }
        shown = next
        return next
    }
}
