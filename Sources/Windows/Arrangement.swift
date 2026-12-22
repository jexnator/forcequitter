import ForcequitterKit
import Foundation
import ModuleKit
import WindowsCore

/// Windows on their way to where they belong: opens the apps that are closed, sends every window
/// to its place and its app to its desktop, waits for what is not there yet, and says how far it
/// got.
@MainActor
final class Arrangement {
    /// What set it in motion.
    enum Cause {
        /// The user. Closed apps are opened, and windows out of reach are waited for.
        case press
        /// The desk a profile was saved on is back. Only what is open is moved.
        case desk
        /// The way back from the last one, likewise.
        case undo
    }

    /// A place, and the window that belongs there if that is known already.
    struct Entry: Equatable {
        let placement: Placement
        var ticket: Int?
    }

    enum News {
        /// Apps that are being started for it, by name.
        case opening([String])
        /// Windows have moved.
        case moved
        /// So many are in place, and what is left has no window within reach.
        case following(Int)
    }

    /// How it went.
    struct Outcome {
        let cause: Cause
        let name: String
        let desk: String
        let isExact: Bool
        let placed: Int
        let total: Int
        /// Apps that are not on this Mac, by name.
        let missing: [String]
        /// Windows that went back to their desktop, and those that stay on another one.
        let returned: Int
        let strays: Int
        /// Those stay for nothing but the other windows of their app.
        let isBound: Bool
        /// Windows left minimized on a desktop out of sight.
        let asleep: Int
        /// Something is not where it was before. Without that there is nothing to take back.
        let hasMoved: Bool
        /// Where every window was before, from the front to the back.
        let former: [Entry]

        var isWhole: Bool { placed == total && strays == 0 && asleep == 0 }
    }

    let cause: Cause
    /// The desk it was started on.
    let desk: String
    private(set) var total: Int
    private let name: String
    private let isExact: Bool
    private let world: WindowsModel.World
    private let context: ModuleContext
    private let onNews: (News) -> Void
    /// Nil if it was dropped because the module is switched off.
    private let onEnd: (Outcome?) -> Void

    /// What has no window yet, with its place in the order from front to back.
    private var left: [(order: Int, entry: Entry)]
    /// Windows that have their place, by ticket.
    private var used: Set<Int> = []
    /// The desktop each of them belongs on, as far as that is known.
    private var homes: [Int: String] = [:]
    /// Windows that were sent to their desktop, and where that is.
    private var sent: [Int: String] = [:]
    private var sentAt = Date.distantPast
    /// Those that stay on another one, and those among them that stay only because their app has
    /// windows elsewhere.
    private var strays: Set<Int> = []
    private var bound: Set<Int> = []
    private var asleep: Set<Int> = []
    /// Apps that were started for it, and those that may still be bringing up windows.
    private var opened: Set<String> = []
    private var opening: Set<String> = []
    private var deadline = Date.distantFuture
    /// How many windows a started app had at the last look, and since when.
    private var seen: [String: (count: Int, since: Date)] = [:]
    private var missing: [String] = []
    private var former: [(rank: Int, entry: Entry)] = []
    private var hasMoved = false

    private var hold: Hold?
    private var next: Hold?
    private var end: Hold?
    private var stopWatching: (@Sendable () -> Void)?
    private var isOver = false

    /// - Parameters:
    ///   - entries: From the front to the back.
    ///   - isExact: They were taken on the desk at hand: then their desktops count as well.
    init(_ cause: Cause, _ name: String, _ entries: [Entry], isExact: Bool, world: WindowsModel.World, context: ModuleContext,
         onNews: @escaping (News) -> Void, onEnd: @escaping (Outcome?) -> Void) {
        self.cause = cause
        self.name = name
        self.isExact = isExact
        self.world = world
        self.context = context
        self.onNews = onNews
        self.onEnd = onEnd
        desk = world.system.setup().key
        left = entries.enumerated().map { ($0.offset, $0.element) }
        total = entries.count
    }

    func start() {
        hold = context.hold(cause == .undo ? "Puts the windows back" : "Arranges the windows of \(name)") { [weak self] in self?.drop() }
        let closed = Arranger.apps(of: left.map(\.entry.placement)).filter { !world.system.isRunning($0.app) }
        if cause == .press {
            open(closed)
        } else {
            left.removeAll { entry in closed.contains { $0.app == entry.entry.placement.app } }
            total = left.count
        }
        // The windows of apps that are open go to their places at once.
        step()
    }

    /// Ends it where it stands, and says how far it got.
    func stop() {
        guard !isOver else { return }
        let returned = sent.filter { world.system.desktop(of: $0.key) == $0.value }, strays = strays.union(sent.keys).subtracting(returned.keys)
        let outcome = Outcome(cause: cause, name: name, desk: desk, isExact: isExact, placed: used.count, total: total, missing: missing, returned: returned.count,
                              strays: strays.count, isBound: strays.isSubset(of: bound), asleep: asleep.count, hasMoved: hasMoved || !sent.isEmpty,
                              former: former.sorted { $0.rank < $1.rank }.map(\.entry))
        finish(outcome)
    }

    /// The hold was released from outside: the module is switched off.
    private func drop() {
        if !isOver { finish(nil) }
    }

    private func finish(_ outcome: Outcome?) {
        isOver = true
        next?.release()
        end?.release()
        stopWatching?()
        hold?.release()
        onEnd(outcome)
    }

    private func open(_ closed: [(app: String, name: String)]) {
        guard !closed.isEmpty else { return }
        opened = Set(closed.map(\.app))
        opening = opened
        // Until every app is started the wait has a wide limit; from then on, the time a start takes.
        deadline = world.now().addingTimeInterval(world.launch * 4)
        onNews(.opening(closed.map(\.name)))
        Task { [weak self, system = world.system] in
            for app in closed {
                let isThere = await system.open(app.app)
                guard let self, !isOver else { return }
                guard !isThere else { continue }
                missing.append(app.name)
                opening.remove(app.app)
                left.removeAll { $0.entry.placement.app == app.app }
            }
            guard let self, !isOver else { return }
            deadline = world.now().addingTimeInterval(world.launch)
        }
    }

    /// The windows are asked of every app in turn, which takes a moment: that happens off the
    /// main thread.
    private func step() {
        Task { [weak self, system = world.system] in
            let windows = await Task.detached { system.windows(everywhere: true) }.value
            self?.place(windows)
        }
    }

    private func again(in seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        next?.release()
        next = context.after(seconds, work)
    }

    private func place(_ windows: [OpenWindow]) {
        guard !isOver else { return }
        let now = world.now(), setup = world.system.setup(), desktops = world.system.desktops(), front = Set(desktops.filter(\.isInFront).map(\.name))
        var isWaiting = false, placed: [(order: Int, window: OpenWindow, isMinimized: Bool)] = []
        for app in Arranger.apps(of: left.map(\.entry.placement)).map(\.app) {
            let free = windows.filter { $0.app == app && !used.contains($0.ticket) }, wanted = left.filter { $0.entry.placement.app == app }
            if opening.contains(app), free.count < wanted.count, now < deadline {
                // A started app brings up its windows one after the other. It is all there once
                // their number has stayed the same for a moment.
                if seen[app]?.count != free.count { seen[app] = (free.count, now) }
                if free.isEmpty || now.timeIntervalSince(seen[app]?.since ?? now) < world.calm {
                    isWaiting = true
                    continue
                }
            }
            opening.remove(app)
            // On the way back it is known which window was where.
            let matches = wanted.allSatisfy { $0.entry.ticket != nil } ? wanted.map { one in free.firstIndex { $0.ticket == one.entry.ticket } }
                : Arranger.match(wanted.map(\.entry.placement), to: free, in: setup)
            for (one, match) in zip(wanted, matches) {
                let placement = one.entry.placement
                guard let match, let frame = Arranger.frame(for: placement, in: setup) else { continue }
                let window = free[match]
                // Where it was, for the way back. An app that was only just opened was nowhere.
                if cause != .undo, !opened.contains(app), let was = Arranger.capture([window], in: setup).first {
                    former.append((windows.firstIndex(of: window) ?? windows.count, Entry(placement: was, ticket: window.ticket)))
                }
                if !Arranger.isSame(window.frame, frame) || window.isMinimized != placement.isMinimized { hasMoved = true }
                // On another desk the desktops belong to other displays.
                if isExact, let home = placement.desktop { homes[window.ticket] = home }
                if window.isMinimized, !placement.isMinimized {
                    // Coming up on a desktop out of sight, it would take the user there.
                    if window.desktop.map(front.contains) ?? true { world.system.setMinimized(false, window.ticket) } else { asleep.insert(window.ticket) }
                }
                world.system.move(window.ticket, to: frame)
                if !window.isMinimized, placement.isMinimized { world.system.setMinimized(true, window.ticket) }
                used.insert(window.ticket)
                left.removeAll { $0.order == one.order }
                placed.append((one.order, window, placement.isMinimized))
            }
        }
        if !placed.isEmpty, !homes.isEmpty, !desktops.isEmpty { bringHome(Set(placed.map(\.window.app)), windows, among: desktops) }
        // From the back to the front, so that what was in front is in front again. A window on
        // another desktop is left where it lies there: raising it could bring its desktop along.
        for one in placed.sorted(by: { $0.order > $1.order }) where !one.isMinimized {
            let desktop = desktops.isEmpty ? nil : sent[one.window.ticket] ?? world.system.desktop(of: one.window.ticket)
            if desktop.map(front.contains) ?? !one.window.isAway { world.system.raise(one.window.ticket) }
        }
        if !placed.isEmpty { onNews(.moved) }
        if left.isEmpty { return conclude() }
        if isWaiting { again(in: world.pace) { [weak self] in self?.step() } } else { follow() }
    }

    /// Brings apps whose windows are on another desktop than they belong on back there. Their
    /// windows have their frames by now, which may have taken one to another display and so to
    /// the desktop in front of it: where each is, is asked again.
    private func bringHome(_ apps: Set<String>, _ windows: [OpenWindow], among desktops: [Desktop]) {
        let own = windows.filter { apps.contains($0.app) }.map { window in
            var window = window
            window.desktop = world.system.desktop(of: window.ticket)
            return window
        }
        let (journeys, strays, bound) = Arranger.journeys(of: own, to: homes, among: desktops)
        self.strays.formUnion(strays)
        self.bound.formUnion(bound)
        for journey in journeys {
            guard let first = journey.tickets.first, world.system.bring(appOf: first, to: journey.desktop) else {
                self.strays.formUnion(journey.tickets)
                continue
            }
            for ticket in journey.tickets { sent[ticket] = journey.desktop }
            sentAt = world.now()
        }
    }

    /// Everything has its place. What is still on its way to another desktop is waited for, so
    /// that the result says where windows are and not where they were sent.
    private func conclude() {
        guard !isOver else { return }
        let isUnderWay = sent.contains { world.system.desktop(of: $0.key) != $0.value }
        guard isUnderWay, world.now().timeIntervalSince(sentAt) < world.arrival else { return stop() }
        again(in: world.pace) { [weak self] in self?.conclude() }
    }

    /// What is left has no window within reach: it is closed, or on a desktop macOS keeps out
    /// of reach. It follows when it comes up, or when the user goes to where it is.
    private func follow() {
        guard cause == .press else { return stop() }
        guard stopWatching == nil else { return }
        onNews(.following(used.count))
        stopWatching = world.system.watch(.reach) { [weak self] in
            Task { @MainActor in
                // A swipe is still moving: what is within reach is read once it has come to rest.
                guard let self, !self.isOver else { return }
                self.again(in: self.world.swipe) { [weak self] in self?.step() }
            }
        }
        end = context.after(world.patience) { [weak self] in self?.stop() }
    }
}
