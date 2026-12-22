import Darwin
import Dispatch
import ForcequitterKit

/// Watches the process table and reports every process that belongs to a blocked target.
///
/// Event driven: one kqueue holds a kernel note per live process and wakes us on fork, exec and exit.
/// There is no polling, so an idle system costs nothing, and nothing runs at all while the block list is empty.
/// A busy system (a build, a shell script) raises hundreds of events a second; those are taken in
/// batches, so the cost stays at a handful of wakeups whatever happens around us.
public final class Sentinel: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ch.jexnator.forcequitter.sentinel", qos: .userInitiated)
    private let onMatch: @Sendable (Target) -> Void
    private var targets: [Target] = []
    private var known = Set<pid_t>()
    private var source: DispatchSourceRead?
    private var descriptor: Int32 = -1
    private var isResting = false

    /// After a batch of events the watch rests this long. A single start is answered at once;
    /// in a burst, a start is noticed this much later at worst.
    private static let rest = DispatchTimeInterval.milliseconds(100)
    private static let notes = NOTE_EXIT | UInt32(NOTE_FORK) | UInt32(NOTE_EXEC)

    /// - Parameter onMatch: Called on a private queue, once per scan for each target found running.
    public init(onMatch: @escaping @Sendable (Target) -> Void) {
        self.onMatch = onMatch
    }

    deinit {
        if isResting { source?.resume() }
        source?.cancel()
    }

    /// Replaces the watched targets and judges every running process against them.
    /// An empty list stops the watch entirely.
    public func watch(_ targets: [Target]) {
        queue.async { [self] in
            self.targets = targets
            known.removeAll()
            if targets.isEmpty { stop() } else { start(); scan() }
        }
    }

    private func start() {
        guard source == nil else { return }
        let descriptor = kqueue()
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        // The descriptor must outlive the source, so it is closed here and nowhere else.
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.descriptor = descriptor
        self.source = source
    }

    private func stop() {
        // A dispatch source must not be cancelled while it is suspended.
        if isResting { source?.resume() }
        isResting = false
        source?.cancel()
        source = nil
        descriptor = -1
    }

    private func drain() {
        guard descriptor >= 0 else { return }
        var events = Array(repeating: kevent(), count: 64)
        var noWait = timespec()
        var forked = false
        while case let count = kevent(descriptor, nil, 0, &events, Int32(events.count), &noWait), count > 0 {
            for event in events.prefix(Int(count)) {
                let pid = pid_t(event.ident)
                if event.fflags & NOTE_EXIT != 0 {
                    known.remove(pid)
                    continue
                }
                if event.fflags & UInt32(NOTE_EXEC) != 0, let target = match(pid) { onMatch(target) }
                if event.fflags & UInt32(NOTE_FORK) != 0 { forked = true }
            }
        }
        if forked { scan() }
        rest()
    }

    /// Stops listening for a moment. Whatever happens meanwhile waits in the kernel queue and is
    /// taken in one go afterwards.
    private func rest() {
        guard let source, !isResting else { return }
        isResting = true
        source.suspend()
        queue.asyncAfter(deadline: .now() + Self.rest) { [weak self] in
            // Stopped or restarted in the meantime: that source has been resumed already.
            guard let self, isResting, self.source === source else { return }
            isResting = false
            source.resume()
        }
    }

    /// Picks up processes we have not seen yet. Repeats until nothing new appears, because a new
    /// process may itself have forked before its note was attached.
    private func scan() {
        guard descriptor >= 0 else { return }
        var hits = Set<Target>(), gone = Set<pid_t>()
        while case let fresh = ProcessTable.pids().filter({ $0 > 0 && !known.contains($0) && !gone.contains($0) }), !fresh.isEmpty {
            for pid in fresh {
                // Attach before reading the path: an exec that slips in between still raises NOTE_EXEC.
                var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_CLEAR),
                                    fflags: Self.notes, data: 0, udata: nil)
                // A process that is gone already gets no note. It must not count as seen either:
                // nothing would ever tell us when its pid is handed to the next process.
                guard kevent(descriptor, &change, 1, nil, 0, nil) == 0 else {
                    gone.insert(pid)
                    continue
                }
                known.insert(pid)
                if let target = match(pid) { hits.insert(target) }
            }
        }
        hits.forEach(onMatch)
    }

    private func match(_ pid: pid_t) -> Target? {
        guard let path = Executable.path(of: pid) else { return nil }
        return targets.first { $0.contains(path) }
    }
}
