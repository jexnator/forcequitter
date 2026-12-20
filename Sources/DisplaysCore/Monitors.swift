import CoreGraphics
import Dispatch
import Foundation
import Hardware

/// Finds the connected displays, works out how each can be reached, and carries changes to them.
/// Talking to a display blocks for tens of milliseconds at a time, so all of it happens on a
/// queue of its own.
public final class Monitors: @unchecked Sendable {
    private struct Wish: Hashable {
        let display: CGDirectDisplayID
        let control: Control
    }

    private let queue = DispatchQueue(label: "ch.jexnator.forcequitter.displays", qos: .userInitiated)
    private let screens: @Sendable () -> [Screen]
    private let buses: @Sendable () -> [DisplayBuses.Found]
    private let probe: @Sendable (any DisplayBus) -> DDC?
    /// Channels of the last survey. Only touched on the queue.
    private var channels: [CGDirectDisplayID: DDC] = [:]
    private let lock = NSLock()
    private var wishes: [Wish: Int] = [:]

    /// - Parameters:
    ///   - screens: What is connected, as CoreGraphics sees it.
    ///   - buses: The control channels that can be reached on this Mac.
    ///   - probe: Finds out whether something on a channel speaks DDC/CI.
    public init(screens: @escaping @Sendable () -> [Screen] = Screen.connected,
                buses: @escaping @Sendable () -> [DisplayBuses.Found] = DisplayBuses.connected,
                probe: @escaping @Sendable (any DisplayBus) -> DDC? = { DDC(probing: $0) }) {
        self.screens = screens
        self.buses = buses
        self.probe = probe
    }

    /// Looks at what is connected and asks every display what it can do.
    public func survey() async -> [Monitor] {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.look()) }
        }
    }

    /// Sends a new value to a display that is reached over its channel. Values that arrive faster
    /// than the display takes them are dropped in favour of the latest, so dragging a slider never
    /// builds up a backlog.
    public func set(_ control: Control, of display: CGDirectDisplayID, to value: Int) {
        let wish = Wish(display: display, control: control)
        lock.withLock { wishes[wish] = value }
        queue.async { [self] in
            // A job that ran before this one may have sent the value already.
            guard let value = lock.withLock({ wishes.removeValue(forKey: wish) }) else { return }
            channels[display]?.set(control, to: value)
        }
    }

    /// Waits until everything that was set has been sent. For tests and for a clean exit.
    public func flush() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    private func look() -> [Monitor] {
        let screens = self.screens()
        let found = buses()
        let pairs = Self.pair(screens, with: found)
        channels.removeAll()
        return screens.map { screen in
            // What macOS controls itself is left to macOS, and never asked over its channel.
            guard !screen.isNative else { return Monitor(screen: screen, reach: .native) }
            guard let index = pairs[screen.id], let channel = probe(found[index].bus) else {
                return Monitor(screen: screen, reach: .shade)
            }
            channels[screen.id] = channel
            let readings = Control.allCases.compactMap { control in channel.get(control).map { (control, $0) } }
            return Monitor(screen: screen, reach: .channel, readings: Dictionary(uniqueKeysWithValues: readings), name: found[index].name)
        }
    }

    /// Decides which channel leads to which display, by the identity each display hands out over
    /// its own channel. Returns the index of the channel per display.
    static func pair(_ screens: [Screen], with found: [DisplayBuses.Found]) -> [CGDirectDisplayID: Int] {
        var pairs: [CGDirectDisplayID: Int] = [:]
        var free = Array(found.indices)
        let externals = screens.filter { !$0.isNative }
        for screen in externals {
            // Two displays of the same make and without serial numbers share an identity. They
            // are taken in the order they appear, which is the best that can be known.
            guard let index = free.firstIndex(where: { found[$0].identity == screen.identity }) else { continue }
            pairs[screen.id] = free.remove(at: index)
        }
        // A display whose identity could not be read is still unmistakable if it is the only one left.
        let unpaired = externals.filter { pairs[$0.id] == nil }
        let anonymous = free.filter { found[$0].identity == nil }
        if unpaired.count == 1, anonymous.count == 1 { pairs[unpaired[0].id] = anonymous[0] }
        return pairs
    }
}
