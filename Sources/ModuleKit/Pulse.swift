import Dispatch
import Foundation

/// The one clock of the app. Whoever samples subscribes with a period; the pulse beats at the
/// shortest one, lets the kernel batch the wakeup with others, and stops entirely once the last
/// subscriber is gone. Modules never touch it: they go through `ModuleContext.sample`.
@MainActor
public final class Pulse {
    private struct Subscriber {
        let period: TimeInterval
        var due: TimeInterval
        let work: @MainActor () -> Void
    }

    private var subscribers: [Int: Subscriber] = [:]
    private var nextID = 0
    private var elapsed: TimeInterval = 0
    /// Seconds between beats while running.
    public private(set) var period: TimeInterval?
    // Only ever cancelled from deinit outside the main actor, which a dispatch source allows.
    private nonisolated(unsafe) var timer: DispatchSourceTimer?

    /// Set while no display is on: nobody can see a reading then, so none is taken.
    /// Subscriptions stay and pick up where they left off.
    public var isResting = false {
        didSet { if isResting != oldValue { retune() } }
    }

    public init() {}

    deinit {
        timer?.cancel()
    }

    public var isRunning: Bool { period != nil }
    /// True if anything is subscribed, running or resting.
    public var hasSubscribers: Bool { !subscribers.isEmpty }

    /// Calls `work` every `seconds` until the returned closure is called.
    public func every(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let id = nextID
        nextID += 1
        subscribers[id] = Subscriber(period: seconds, due: elapsed + seconds, work: work)
        retune()
        return { [weak self] in
            self?.subscribers[id] = nil
            self?.retune()
        }
    }

    private func retune() {
        let shortest = isResting ? nil : subscribers.values.map(\.period).min()
        guard shortest != period else { return }
        timer?.cancel()
        timer = nil
        period = shortest
        guard let shortest else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        // A tenth of leeway lets the kernel fold this wakeup into one that happens anyway.
        timer.schedule(deadline: .now() + shortest, repeating: shortest, leeway: .milliseconds(Int(shortest * 100)))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.beat() }
        }
        timer.resume()
        self.timer = timer
    }

    /// One beat. Internal, so tests can drive the clock by hand.
    func beat() {
        guard let period else { return }
        elapsed += period
        for (id, subscriber) in subscribers where elapsed + 0.001 >= subscriber.due {
            subscribers[id]?.due += subscriber.period
            subscriber.work()
        }
    }
}
