import CoreGraphics
import Foundation
import Observation

/// Handle to something a module keeps alive. Releasing it twice is harmless.
@MainActor
public final class Hold {
    private var end: (@MainActor () -> Void)?

    init(_ end: @escaping @MainActor () -> Void) {
        self.end = end
    }

    public func release() {
        let end = self.end
        self.end = nil
        end?()
    }
}

/// A module's only door to anything that runs or lingers: clocks, observers, delayed work.
///
/// Everything handed out here is entered in a ledger. Switching the module off releases every
/// entry, so "off costs nothing" does not depend on a module cleaning up after itself, and the
/// tests can assert it by looking at the ledger.
@MainActor
public final class ModuleContext {
    /// What the shell shares with every module.
    public let host: ModuleHost
    /// Folder for the module's own files.
    public let directory: URL
    /// The module's name as the user reads it, for what is listed next to other modules' things.
    public let name: String

    private struct Sample {
        let id: Int
        let period: TimeInterval
        let note: String
        /// Runs whether or not the module can be seen, for readings the menu bar shows.
        let isConstant: Bool
        let work: @MainActor () -> Void
        var cancel: (@MainActor () -> Void)?
    }

    private let pulse: Pulse
    private var samples: [Sample] = []
    private var holds: [Int: (note: String?, hold: Hold)] = [:]
    private var nextID = 0
    private var isRevoked = false
    private(set) var isWatched = false

    public init(host: ModuleHost, directory: URL, pulse: Pulse, name: String = "") {
        self.host = host
        self.directory = directory
        self.pulse = pulse
        self.name = name
    }

    /// Repeats `work` while the module can be seen, and never otherwise. The only clock a module gets.
    /// - Parameters:
    ///   - note: Says what runs, in words the list of modules can show.
    ///   - always: Keeps it running while the module is out of sight. Only for what the user asked
    ///     to see elsewhere, such as a reading in the menu bar; the pulse still rests while no
    ///     display is on.
    @discardableResult
    public func sample(every seconds: TimeInterval, _ note: String, always: Bool = false, _ work: @escaping @MainActor () -> Void) -> Hold {
        guard !isRevoked else { return Hold {} }
        let id = nextID
        nextID += 1
        samples.append(Sample(id: id, period: seconds, note: note, isConstant: always, work: work,
                              cancel: isWatched || always ? pulse.every(seconds, work) : nil))
        return Hold { [weak self] in
            guard let self, let index = samples.firstIndex(where: { $0.id == id }) else { return }
            samples.remove(at: index).cancel?()
        }
    }

    /// Enters something event-driven the module keeps alive (a kernel queue, an observer), so that
    /// switching the module off is guaranteed to end it.
    /// - Parameter note: Says what is being held, in words the list of modules can show.
    @discardableResult
    public func hold(_ note: String, release: @escaping @MainActor () -> Void) -> Hold {
        enter(note, release: release)
    }

    /// Hooks into the stream of input events, to take over a key or to lock the keyboard.
    /// Nil if macOS does not allow it yet, see `Permission.accessibility`.
    /// - Parameters:
    ///   - events: The kinds of events the handler gets to see, and no others.
    ///   - handler: Returns true to swallow the event.
    public func tap(_ events: CGEventMask, _ note: String, handler: @escaping @MainActor (CGEvent) -> Bool) -> Hold? {
        guard !isRevoked, let tap = EventTap(events, handler: handler) else { return nil }
        return enter(note) { tap.stop() }
    }

    /// Offers a shortcut that works in every app. It appears in the list of shortcuts, where the
    /// user can give it other keys or none. Nothing runs until it is pressed.
    /// - Parameters:
    ///   - id: Stable name, under which the user's choice is remembered.
    ///   - title: What it does, in the words of a command.
    ///   - icon: What it does, drawn; without one the module's sign stands for it.
    ///   - fallback: The keys it has until the user chooses others.
    @discardableResult
    public func shortcut(_ id: String, _ title: String, icon: Command.Icon? = nil, fallback: Shortcut? = nil,
                         action: @escaping @MainActor () -> Void) -> Hold {
        guard !isRevoked else { return Hold {} }
        host.shortcuts.offer(id, title, group: name, icon: icon, fallback: fallback, action: action)
        return enter(nil) { [host] in host.shortcuts.withdraw(id) }
    }

    /// Runs `work` once after a delay, unless the returned hold is released or the module is
    /// switched off first.
    /// - Parameter countsSleep: The time the Mac sleeps counts as well, as it has to for what is
    ///   promised by the clock on the wall.
    @discardableResult
    public func after(_ seconds: TimeInterval, countsSleep: Bool = false, _ work: @escaping @MainActor () -> Void) -> Hold {
        final class Pending: @unchecked Sendable {
            var item: DispatchWorkItem?
        }
        let pending = Pending()
        let hold = enter(nil) { pending.item?.cancel() }
        let item = DispatchWorkItem {
            MainActor.assumeIsolated {
                hold.release()
                work()
            }
        }
        pending.item = item
        if countsSleep {
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + seconds, execute: item)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        }
        return hold
    }

    /// Calls `onChange` whenever a value read from observable state turns into a different one.
    /// Event-driven: nothing runs until the state changes.
    public func track<Value: Equatable>(_ read: @escaping @MainActor () -> Value, onChange: @escaping @MainActor (Value) -> Void) {
        let tracker = Tracker(read: read, onChange: onChange)
        enter(nil) { tracker.isActive = false }
        tracker.arm()
    }

    // MARK: Registry side

    /// What the module holds right now, in words. Empty means it costs nothing at this moment.
    var notes: [String] {
        holds.sorted { $0.key < $1.key }.compactMap(\.value.note) + samples.filter { $0.cancel != nil }.map(\.note)
    }

    var isClear: Bool { holds.isEmpty && samples.isEmpty }

    /// Starts or stops the module's clocks as it comes into view or goes out of it.
    func watch(_ isWatched: Bool) {
        guard isWatched != self.isWatched else { return }
        self.isWatched = isWatched
        for index in samples.indices where !samples[index].isConstant {
            samples[index].cancel?()
            samples[index].cancel = isWatched ? pulse.every(samples[index].period, samples[index].work) : nil
        }
    }

    /// Takes back everything, and hands out nothing from here on.
    func revoke() {
        watch(false)
        isRevoked = true
        samples.forEach { $0.cancel?() }
        samples.removeAll()
        holds.values.forEach { $0.hold.release() }
    }

    @discardableResult
    private func enter(_ note: String?, release: @escaping @MainActor () -> Void) -> Hold {
        guard !isRevoked else {
            release()
            return Hold {}
        }
        let id = nextID
        nextID += 1
        let hold = Hold { [weak self] in
            self?.holds[id] = nil
            release()
        }
        holds[id] = (note, hold)
        return hold
    }
}

/// Re-arms `withObservationTracking`, which reports a change only once.
@MainActor
private final class Tracker<Value: Equatable> {
    var isActive = true
    private var last: Value?
    private let read: @MainActor () -> Value
    private let onChange: @MainActor (Value) -> Void

    init(read: @escaping @MainActor () -> Value, onChange: @escaping @MainActor (Value) -> Void) {
        self.read = read
        self.onChange = onChange
    }

    func arm() {
        last = withObservationTracking(read) { [weak self] in
            // Reported before the value is stored, possibly off the main actor: look again once it is.
            Task { @MainActor in self?.changed() }
        }
    }

    private func changed() {
        guard isActive else { return }
        let before = last
        arm()
        if let last, last != before { onChange(last) }
    }
}
