import Foundation

/// The other end of a connection to the helper, as a handler sees it. Lives on the helper's one
/// serial queue, like everything that touches it.
public final class Peer: @unchecked Sendable {
    private var endings: [String: @Sendable () -> Void] = [:]
    private let cut: @Sendable () -> Void

    /// - Parameter cut: Closes the connection from the helper's side.
    public init(cut: @escaping @Sendable () -> Void = {}) {
        self.cut = cut
    }

    /// Registers work for the moment the connection ends, however it ends: the app let go,
    /// quit or crashed. One entry per name; nil takes it out again.
    public func onEnd(_ name: String, _ work: (@Sendable () -> Void)?) {
        endings[name] = work
    }

    /// The connection is gone.
    public func end() {
        let all = endings.values
        endings = [:]
        all.forEach { $0() }
    }

    /// Hangs up on the app, which is how it learns that something it held was taken back.
    public func drop() {
        cut()
    }
}

/// A change to the hardware that the helper keeps up for a connected app.
///
/// Fan speeds and power-adapter state do not undo themselves, so nothing of the kind is ever set
/// and forgotten. It is held: for as long as the app that asked stays connected and the helper's
/// own check says it is still safe. The lease ends, and the change is taken back, when the app
/// lets go, quits or crashes, when the check fails, and when the helper is told to exit. Should
/// the helper itself die, the marker it left tells the next one to take the change back first.
public final class Lease: @unchecked Sendable {
    /// Number of leases held right now. The helper does not exit while this is above zero.
    nonisolated(unsafe) public private(set) static var active = 0

    private let name: String
    private let marker: URL
    private let queue: DispatchQueue
    private let period: TimeInterval
    private let check: @Sendable () -> Bool
    private let release: @Sendable () -> Void
    private var timer: DispatchSourceTimer?
    private var holders: [Peer] = []

    /// - Parameters:
    ///   - name: One word, also the name of the marker file.
    ///   - queue: The helper's serial queue.
    ///   - seconds: How often `check` runs while the lease is held.
    ///   - directory: Where the marker goes. Root's runtime folder, which macOS empties at boot.
    ///   - check: Looks after the change and returns whether it may stay.
    ///   - release: Takes the change back. Must be safe to call when nothing is held.
    public init(_ name: String, queue: DispatchQueue, every seconds: TimeInterval, directory: URL = URL(fileURLWithPath: "/var/run"),
                check: @escaping @Sendable () -> Bool, release: @escaping @Sendable () -> Void) {
        self.name = name
        self.queue = queue
        period = seconds
        marker = directory.appending(path: "\(Identity.helper).\(name)")
        self.check = check
        self.release = release
    }

    public var isHeld: Bool { timer != nil }

    /// Starts holding for a peer, or passes a lease that is already held on to it.
    public func begin(for peer: Peer) {
        holders.forEach { $0.onEnd(name, nil) }
        holders = []
        join(peer) { [weak self] in self?.end() }
    }

    /// Starts holding for a peer, next to those it is held for already.
    /// - Parameter onLeave: The peer is gone. What it held is the caller's to take back: with
    ///   `leave` while others hold on, with `end` otherwise.
    public func join(_ peer: Peer, onLeave: @escaping @Sendable () -> Void) {
        if !holders.contains(where: { $0 === peer }) { holders.append(peer) }
        peer.onEnd(name, onLeave)
        guard timer == nil else { return }
        FileManager.default.createFile(atPath: marker.path, contents: nil)
        Self.active += 1
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in
            guard let self, !check() else { return }
            // Taken back by the helper's own judgement: the app is told by losing the line.
            end().forEach { $0.drop() }
        }
        timer.schedule(deadline: .now() + period, repeating: period, leeway: .milliseconds(200))
        timer.resume()
        self.timer = timer
    }

    /// One of several lets go; the others hold on.
    public func leave(_ peer: Peer) {
        peer.onEnd(name, nil)
        holders.removeAll { $0 === peer }
    }

    /// Takes the change back and stops looking after it. Safe to call at any time.
    /// - Returns: Whom it was held for until now.
    @discardableResult
    public func end() -> [Peer] {
        let holders = holders
        self.holders = []
        holders.forEach { $0.onEnd(name, nil) }
        release()
        guard let timer else { return holders }
        timer.cancel()
        self.timer = nil
        Self.active -= 1
        try? FileManager.default.removeItem(at: marker)
        return holders
    }

    /// Called once when the helper starts. A marker without a lease means the last helper died
    /// while it was holding: the change is taken back before anything else happens.
    /// - Parameter undo: Takes back what a helper that is gone left behind.
    public func recover(_ undo: () -> Void) {
        guard FileManager.default.fileExists(atPath: marker.path) else { return }
        undo()
        try? FileManager.default.removeItem(at: marker)
    }
}
