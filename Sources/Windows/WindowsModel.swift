import ForcequitterKit
import Foundation
import ModuleKit
import Observation
import WindowsCore

/// State and behaviour behind Windows: arrangements kept under a name for each desk setup, and
/// places a single window can be sent to.
@MainActor
@Observable
public final class WindowsModel {
    enum Area: String, CaseIterable {
        case profiles, arrange

        var title: String {
            self == .profiles ? "Profiles" : "Arrange"
        }
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        var system: any WindowSystem = SystemWindows()
        var now: @Sendable () -> Date = { Date() }
        /// The time between two looks while started apps bring up their windows.
        var pace: TimeInterval = 0.4
        /// How long a started app gets for that.
        var launch: TimeInterval = 12
        /// How long the number of its windows has to stay the same to count as all there.
        var calm: TimeInterval = 1.5
        /// How long windows on other desktops are waited for.
        var patience: TimeInterval = 180
        /// The time a desktop takes to come to rest after a swipe.
        var swipe: TimeInterval = 0.7
        /// How long a window gets to arrive on another desktop. It is there at once as a rule;
        /// one that was just coming up from the Dock finishes that first.
        var arrival: TimeInterval = 1.5
    }

    /// A profile on its way into place.
    private struct Run {
        /// Tells this run from an earlier one of the same profile.
        let id = UUID()
        let profile: Profile.ID
        let name: String
        let total: Int
        let isExact: Bool
        /// What has no window yet, with its place in the order from front to back.
        var left: [(order: Int, placement: Placement)]
        /// Windows that have their place, by ticket.
        var used: Set<Int> = []
        /// The desktop each of them belongs on, as far as the profile knows it.
        var homes: [Int: String] = [:]
        /// Windows that were sent to their desktop, and where that is.
        var sent: [Int: String] = [:]
        var sentAt = Date.distantPast
        /// Those that stay on another one.
        var strays: Set<Int> = []
        /// Those among the strays that stay only because their app has windows elsewhere.
        var bound: Set<Int> = []
        /// Minimized windows on a desktop out of sight, which are left down.
        var asleep: Set<Int> = []
        /// Apps that were started for it and may still be bringing up windows.
        var opening: Set<String>
        var deadline: Date
        /// How many windows a started app had at the last look, and since when.
        var seen: [String: (count: Int, since: Date)] = [:]
        /// Apps of the profile that are not on this Mac, by name.
        var missing: [String] = []
        var isFollowing = false
    }

    /// The keys a place has until the user chooses others: ⌃⌥ with the arrows for the halves,
    /// and with the letters window tools have used for years for the rest.
    static let keys: [(tile: Tile, keys: Shortcut)] = [
        (.leftHalf, .controlOption(123, "←")), (.rightHalf, .controlOption(124, "→")), (.topHalf, .controlOption(126, "↑")), (.bottomHalf, .controlOption(125, "↓")),
        (.topLeft, .controlOption(32, "U")), (.topRight, .controlOption(34, "I")), (.bottomLeft, .controlOption(38, "J")), (.bottomRight, .controlOption(40, "K")),
        (.firstThird, .controlOption(2, "D")), (.centerThird, .controlOption(3, "F")), (.lastThird, .controlOption(5, "G")),
        (.firstTwoThirds, .controlOption(14, "E")), (.lastTwoThirds, .controlOption(17, "T")), (.maximize, .controlOption(36, "↩")), (.center, .controlOption(8, "C")),
    ]

    private(set) var isAllowed = true
    private(set) var setup = Setup([])
    /// The windows of the desktops in front, from the front to the back.
    private(set) var windows: [OpenWindow] = []
    /// A picture of the windows is being taken.
    private(set) var isCapturing = false
    private(set) var profiles: [Profile] = []
    var area = Area.profiles
    /// The window picked on the map, by its ticket.
    private(set) var selected: Int?
    /// The profile whose row is open.
    private(set) var picked: Profile.ID?
    private(set) var renaming: Profile.ID?
    /// What is typed into the text field: a name.
    var draft = ""
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?
    /// The profile that is on its way into place.
    private(set) var arranging: Profile.ID?
    /// Its windows on other desktops are still waited for.
    private(set) var isFollowing = false

    @ObservationIgnored private let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<[Profile]>
    @ObservationIgnored private var isOnScreen = false
    @ObservationIgnored private var watching: Hold?
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private var offered: [Hold] = []
    @ObservationIgnored private var looks = 0
    /// Where a window was before it was sent to a place, and where it was sent last: the way back.
    @ObservationIgnored private var origins: [Int: (from: CGRect, to: CGRect)] = [:]
    @ObservationIgnored private var run: Run?
    @ObservationIgnored private var runHold: Hold?
    @ObservationIgnored private var runStep: Hold?
    @ObservationIgnored private var runEnd: Hold?
    @ObservationIgnored private var runWatch: (@Sendable () -> Void)?

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World())
    }

    /// - Parameter profiles: What is there instead of the stored profiles, for previews.
    init(context: ModuleContext, world: World, profiles: [Profile]? = nil) {
        self.context = context
        self.world = world
        store = Store(file: context.directory.appending(path: "windows.json"))
        self.profiles = profiles ?? store.load() ?? []
    }

    // MARK: Lifecycle

    /// Offers the shortcuts. They cost nothing until one is pressed: a press asks macOS for the
    /// window in front and moves it.
    public func start() {
        for (tile, keys) in Self.keys {
            context.shortcut("windows.\(tile.rawValue)", "Window: \(tile.title.lowercased())", icon: tile.icon, fallback: keys) { [weak self] in self?.tileFront(tile) }
        }
        context.shortcut("windows.next", "Window: next display", icon: .symbol("arrow.right.to.line"), fallback: .controlOption(124, "→", command: true)) { [weak self] in
            self?.hopFront(1)
        }
        context.shortcut("windows.previous", "Window: previous display", icon: .symbol("arrow.left.to.line"), fallback: .controlOption(123, "←", command: true)) { [weak self] in
            self?.hopFront(-1)
        }
        context.shortcut("windows.back", "Window: back where it was", icon: .symbol("arrow.uturn.backward"), fallback: .controlOption(51, "⌫")) { [weak self] in
            self?.takeBackFront()
        }
        offerProfiles()
    }

    /// Follows the windows only while they can be seen. macOS says when a desktop or an app
    /// comes or goes; nothing is polled.
    public func attention(_ isOnScreen: Bool) {
        self.isOnScreen = isOnScreen
        guard isOnScreen else {
            watching?.release()
            watching = nil
            // A profile that is still on its way says how it went once it is there.
            if run == nil { clearNotice() }
            return
        }
        look()
        guard watching == nil else { return }
        let stop = world.system.watch { [weak self] in
            Task { @MainActor in self?.look() }
        }
        watching = context.hold("Follows which windows are within reach") { stop() }
    }

    public func stop() {}

    /// Reads the displays and the windows. The windows are asked of every app in turn, which
    /// takes a moment: that happens off the main thread.
    /// - Parameters:
    ///   - everywhere: The windows of desktops that are not in front as well, for a profile.
    ///     What is shown stays what is in front.
    ///   - work: Gets every window that was read.
    private func look(everywhere: Bool = false, then work: @escaping @MainActor ([OpenWindow]) -> Void = { _ in }) {
        isAllowed = world.system.isAllowed
        let setup = world.system.setup()
        if setup != self.setup { self.setup = setup }
        guard isAllowed else {
            if !windows.isEmpty { windows = [] }
            return work([])
        }
        looks += 1
        let system = world.system, number = looks
        Task { [weak self] in
            let windows = await Task.detached { system.windows(everywhere: everywhere) }.value
            guard let self else { return }
            // Of two looks that overlap, the later one says what is shown.
            if number == looks { take(windows.filter { !$0.isAway }) }
            work(windows)
        }
    }

    private func take(_ windows: [OpenWindow]) {
        if windows != self.windows { self.windows = windows }
        if let selected, !windows.contains(where: { $0.ticket == selected }) { self.selected = nil }
    }

    // MARK: What the views read

    var selection: OpenWindow? {
        windows.first { $0.ticket == selected }
    }

    /// The window a place is sent to: the one that is picked, or else the one in front.
    var target: OpenWindow? {
        selection ?? windows.first { !$0.isMinimized }
    }

    /// What a profile holds for the desk setup at hand, and whether it was saved on it.
    func picture(of profile: Profile) -> (placements: [Placement], isExact: Bool) {
        profile.variant(for: setup).map { ($0.variant.placements, $0.isExact) } ?? ([], false)
    }

    static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    // MARK: Single windows

    func pick(_ ticket: Int?) {
        selected = selected == ticket ? nil : ticket
    }

    /// Sends the picked window, or else the one in front, to a place on its display.
    func send(_ tile: Tile) {
        guard let window = target else { return }
        move(window) { tile.next(in: $0.visible, window: window.frame) }
    }

    /// Sends it to the same place on the next display.
    func hop(_ step: Int) {
        guard let window = target else { return }
        move(window) { desk in self.setup.desk(after: desk, step: step).map { Arranger.hop(window.frame, from: desk, to: $0) } }
    }

    /// The same for the window the user is working in, from a shortcut pressed anywhere.
    func tileFront(_ tile: Tile) {
        guard let window = front() else { return }
        move(window) { tile.next(in: $0.visible, window: window.frame) }
    }

    func hopFront(_ step: Int) {
        guard let window = front() else { return }
        move(window) { desk in self.setup.desk(after: desk, step: step).map { Arranger.hop(window.frame, from: desk, to: $0) } }
    }

    /// Puts the window the user is working in back where it was before it was sent to a place.
    func takeBackFront() {
        guard let window = front() else { return }
        guard let origin = origins[window.ticket] else {
            return context.host.announce("\(window.appName) is where you put it.", detail: "There is no place to take it back from.")
        }
        guard world.system.move(window.ticket, to: origin.from) else { return }
        origins[window.ticket] = nil
        if let index = windows.firstIndex(where: { $0.ticket == window.ticket }) { windows[index].frame = origin.from }
        if isOnScreen { look() }
    }

    private func front() -> OpenWindow? {
        guard world.system.isAllowed else {
            refuse()
            return nil
        }
        // Asked afresh: a shortcut is pressed while nothing is being followed.
        setup = world.system.setup()
        guard let window = world.system.front() else {
            context.host.announce("No window to move.", detail: "None is in front on this desktop.", isAlert: true)
            return nil
        }
        return window
    }

    private func move(_ window: OpenWindow, to target: (Desk) -> CGRect?) {
        guard let desk = setup.desk(for: window.frame), let frame = target(desk) else { return }
        guard world.system.move(window.ticket, to: frame) else {
            return say(Headline(title: "\(window.appName) keeps its window where it is.", detail: "It did not take the move.", isAlert: true))
        }
        // The way back leads to where the window was before the first of several places in a
        // row. A window the user moved by hand since then starts anew from where it is now.
        if let origin = origins[window.ticket], Self.isNear(origin.to, window.frame) {
            origins[window.ticket] = (origin.from, frame)
        } else {
            origins[window.ticket] = (window.frame, frame)
        }
        // Shown at once where it was sent; the look right after says where it really came to rest.
        if let index = windows.firstIndex(where: { $0.ticket == window.ticket }) { windows[index].frame = frame }
        if isOnScreen { look() }
    }

    /// Whether a window still is where it was sent, give or take what apps round to.
    private static func isNear(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= 12 && abs(lhs.minY - rhs.minY) <= 12 && abs(lhs.width - rhs.width) <= 12 && abs(lhs.height - rhs.height) <= 12
    }

    // MARK: Profiles

    func pickProfile(_ id: Profile.ID?) {
        picked = picked == id ? nil : id
        if renaming != nil, renaming != picked { stopRenaming() }
    }

    /// Whether a profile holds and places every desktop in one go. Where macOS keeps the other
    /// desktops out of reach, it is one desktop at a time.
    var reachesEveryDesktop: Bool { world.system.reachesEveryDesktop }

    /// Keeps the windows as they are under a name, those of every desktop that can be reached.
    /// A name that is taken gets a new picture for the desk setup at hand; the pictures of
    /// other setups stay.
    func keep(as name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        capture { [weak self] variant, away in
            guard let self else { return }
            if let index = profiles.firstIndex(where: { Self.isSame($0.name, name) }) {
                profiles[index].variants[setup.key] = variant
            } else {
                profiles.append(Profile(name: name, variants: [setup.key: variant]))
            }
            persist()
            draft = ""
            show(Headline(title: "\(profiles.first { Self.isSame($0.name, name) }?.name ?? name) is kept.",
                          detail: Self.contents(variant.placements) + (away > 0 && Self.desktops(of: variant.placements) < 2 ? " on every desktop, for this desk." : ", for this desk.")))
            context.host.acknowledge()
        }
    }

    /// Adds the windows of the desktop in front to what a profile already holds for this desk
    /// setup: the way to a profile that spans several desktops where macOS hands out one at a time.
    func add(to profile: Profile) {
        capture { [weak self] fresh, _ in
            guard let self, let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
            var variant = profiles[index].variants[setup.key] ?? Profile.Variant(setup: setup.title, placements: [], savedAt: world.now())
            // A window that is in the picture already takes its new place; the others join at the back.
            for placement in fresh.placements {
                if let old = variant.placements.firstIndex(where: { $0.app == placement.app && $0.title == placement.title }) {
                    variant.placements[old] = placement
                } else {
                    variant.placements.append(placement)
                }
            }
            variant.savedAt = world.now()
            profiles[index].variants[setup.key] = variant
            persist()
            show(Headline(title: "\(profile.name) holds this desktop too.", detail: Self.contents(variant.placements) + " in all."))
            context.host.acknowledge()
        }
    }

    /// Takes down the windows within reach at the user's press and hands the picture over, with
    /// how many of them are on a desktop that is not in front. Nothing is handed over, and the
    /// reason is said, if there is nothing to take down.
    private func capture(then keep: @escaping @MainActor (Profile.Variant, Int) -> Void) {
        guard world.system.isAllowed else { return refuse() }
        guard !isCapturing else { return }
        isCapturing = true
        look(everywhere: true) { [weak self] windows in
            guard let self else { return }
            isCapturing = false
            let placements = Arranger.capture(windows, in: setup)
            guard !placements.isEmpty else {
                return show(Headline(title: "No window within reach.", detail: reachesEveryDesktop ? "There is nothing to keep." : "There is nothing to keep on this desktop.", isAlert: true))
            }
            keep(Profile.Variant(setup: setup.title, placements: placements, savedAt: world.now()), windows.count(where: \.isAway))
        }
    }

    func startRenaming(_ profile: Profile) {
        picked = profile.id
        renaming = profile.id
        draft = profile.name
    }

    func stopRenaming() {
        renaming = nil
        draft = ""
    }

    func keepName() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = profiles.firstIndex(where: { $0.id == renaming }), !name.isEmpty else { return stopRenaming() }
        guard !profiles.contains(where: { $0.id != renaming && Self.isSame($0.name, name) }) else {
            return show(Headline(title: "There is a \(name) already.", detail: "Two profiles of one name could not be told apart.", isAlert: true))
        }
        profiles[index].name = name
        persist()
        stopRenaming()
    }

    /// Takes a profile off the list. The headline offers the way back.
    func remove(_ profile: Profile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        if arranging == profile.id { endRun() }
        profiles.remove(at: index)
        if picked == profile.id { picked = nil }
        if renaming == profile.id { stopRenaming() }
        persist()
        show(Headline(title: "\(profile.name) is gone.", detail: "Its windows stay where they are.", offer: .init("Undo") { [weak self] in
            guard let self, !profiles.contains(where: { $0.id == profile.id }) else { return }
            profiles.insert(profile, at: min(index, profiles.count))
            persist()
            clearNotice()
        }))
    }

    private func persist() {
        do {
            try store.save(profiles)
        } catch {
            show(Headline(title: "The profiles could not be written.", detail: error.localizedDescription, isAlert: true))
        }
        offerProfiles()
    }

    /// Every profile can have keys of its own; none has any until the user gives it some.
    private func offerProfiles() {
        offered.forEach { $0.release() }
        offered = profiles.map { profile in
            context.shortcut("windows.profile.\(profile.id.uuidString)", "Arrange: \(profile.name)", icon: .symbol("rectangle.3.group")) { [weak self] in
                guard let self, let profile = profiles.first(where: { $0.id == profile.id }) else { return }
                arrange(profile)
            }
        }
    }

    static func isSame(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// "9 windows in 5 apps", "9 windows in 5 apps on 3 desktops".
    static func contents(_ placements: [Placement]) -> String {
        let desktops = desktops(of: placements)
        return "\(count(placements.count, "window")) in \(count(Arranger.apps(of: placements).count, "app"))" + (desktops > 1 ? " on \(desktops) desktops" : "")
    }

    /// How many desktops a picture knows its windows on. None in one from before they were kept.
    static func desktops(of placements: [Placement]) -> Int {
        Set(placements.compactMap(\.desktop)).count
    }

    /// Whether taking a profile's picture again would add which desktops its windows are on.
    func lacksDesktops(_ profile: Profile) -> Bool {
        world.system.bringsApps && Self.desktops(of: picture(of: profile).placements) == 0
    }

    // MARK: Putting a profile in place

    /// Opens the apps of a profile that are closed, and sends every window to its place, on
    /// whatever desktop it is. Where macOS keeps other desktops out of reach, their windows
    /// follow when the user goes there.
    func arrange(_ profile: Profile) {
        guard world.system.isAllowed else { return refuse() }
        if run != nil { endRun() }
        setup = world.system.setup()
        guard let (variant, isExact) = profile.variant(for: setup), !variant.placements.isEmpty else { return }
        let closed = Arranger.apps(of: variant.placements).filter { !world.system.isRunning($0.app) }
        // Until every app is started the wait has a wide limit; from then on, the time a start takes.
        let run = Run(profile: profile.id, name: profile.name, total: variant.placements.count, isExact: isExact,
                      left: variant.placements.enumerated().map { ($0.offset, $0.element) }, opening: Set(closed.map(\.app)),
                      deadline: world.now().addingTimeInterval(world.launch * 4))
        self.run = run
        arranging = profile.id
        runHold = context.hold("Arranges the windows of \(profile.name)") { [weak self] in self?.dropRun() }
        if !closed.isEmpty {
            show(Headline(title: "Opening \(Self.list(closed.map(\.name))).", detail: "Their windows go to their places as they come up."), staying: true)
            let system = world.system
            Task { [weak self] in
                for app in closed {
                    let isThere = await system.open(app.app)
                    guard let self, self.run?.id == run.id else { return }
                    guard !isThere else { continue }
                    self.run?.missing.append(app.name)
                    self.run?.opening.remove(app.app)
                    self.run?.left.removeAll { $0.placement.app == app.app }
                }
                guard let self, self.run?.id == run.id else { return }
                self.run?.deadline = world.now().addingTimeInterval(world.launch)
            }
        }
        // The windows of apps that are open go to their places at once.
        step()
    }

    /// Ends what is under way and says how far it got.
    func stopArranging() {
        guard run != nil else { return }
        finish()
    }

    private func step() {
        guard run != nil else { return }
        look(everywhere: true) { [weak self] windows in self?.place(windows) }
    }

    private func place(_ windows: [OpenWindow]) {
        guard var run else { return }
        let now = world.now(), desktops = world.system.desktops(), front = Set(desktops.filter(\.isInFront).map(\.name))
        var isWaiting = false, placed: [(order: Int, window: OpenWindow, isMinimized: Bool)] = []
        for app in Arranger.apps(of: run.left.map(\.placement)).map(\.app) {
            let free = windows.filter { $0.app == app && !run.used.contains($0.ticket) }, wanted = run.left.filter { $0.placement.app == app }
            if run.opening.contains(app), free.count < wanted.count, now < run.deadline {
                // A started app brings up its windows one after the other. It is all there once
                // their number has stayed the same for a moment.
                if run.seen[app]?.count != free.count { run.seen[app] = (free.count, now) }
                if free.isEmpty || now.timeIntervalSince(run.seen[app]?.since ?? now) < world.calm {
                    isWaiting = true
                    continue
                }
            }
            run.opening.remove(app)
            for (entry, match) in zip(wanted, Arranger.match(wanted.map(\.placement), to: free)) {
                guard let match, let frame = Arranger.frame(for: entry.placement, in: setup) else { continue }
                let window = free[match]
                // On another desk the profile's desktops belong to other displays.
                if run.isExact, let home = entry.placement.desktop { run.homes[window.ticket] = home }
                if window.isMinimized, !entry.placement.isMinimized {
                    // Coming up on a desktop out of sight, it would take the user there.
                    if window.desktop.map(front.contains) ?? true { world.system.setMinimized(false, window.ticket) } else { run.asleep.insert(window.ticket) }
                }
                world.system.move(window.ticket, to: frame)
                if !window.isMinimized, entry.placement.isMinimized { world.system.setMinimized(true, window.ticket) }
                run.used.insert(window.ticket)
                run.left.removeAll { $0.order == entry.order }
                placed.append((entry.order, window, entry.placement.isMinimized))
            }
        }
        if !placed.isEmpty, !run.homes.isEmpty, !desktops.isEmpty { bringHome(Set(placed.map(\.window.app)), windows, among: desktops, in: &run) }
        // From the back to the front, so that what was in front is in front again. A window on
        // another desktop is left where it lies there: raising it could bring its desktop along.
        for entry in placed.sorted(by: { $0.order > $1.order }) where !entry.isMinimized {
            let desktop = desktops.isEmpty ? nil : run.sent[entry.window.ticket] ?? world.system.desktop(of: entry.window.ticket)
            if desktop.map(front.contains) ?? !entry.window.isAway { world.system.raise(entry.window.ticket) }
        }
        self.run = run
        if !placed.isEmpty, isOnScreen { look() }
        if run.left.isEmpty { return conclude() }
        if isWaiting {
            runStep?.release()
            runStep = context.after(world.pace) { [weak self] in self?.step() }
        } else {
            follow()
        }
    }

    /// Brings apps whose windows are on another desktop than the profile holds them on back
    /// there. Their windows have their frames by now, which may have taken one to another
    /// display and so to the desktop in front of it: where each is, is asked again.
    private func bringHome(_ apps: Set<String>, _ windows: [OpenWindow], among desktops: [Desktop], in run: inout Run) {
        let own = windows.filter { apps.contains($0.app) }.map { window in
            var window = window
            window.desktop = world.system.desktop(of: window.ticket)
            return window
        }
        let (journeys, strays, bound) = Arranger.journeys(of: own, to: run.homes, among: desktops)
        run.strays.formUnion(strays)
        run.bound.formUnion(bound)
        for journey in journeys {
            guard let first = journey.tickets.first, world.system.bring(appOf: first, to: journey.desktop) else {
                run.strays.formUnion(journey.tickets)
                continue
            }
            for ticket in journey.tickets { run.sent[ticket] = journey.desktop }
            run.sentAt = world.now()
        }
    }

    /// Everything has its place. What is still on its way to another desktop is waited for, so
    /// that the result says where windows are and not where they were sent.
    private func conclude() {
        guard let run else { return }
        let isUnderWay = run.sent.contains { world.system.desktop(of: $0.key) != $0.value }
        guard isUnderWay, world.now().timeIntervalSince(run.sentAt) < world.arrival else { return finish() }
        runStep?.release()
        runStep = context.after(world.pace) { [weak self] in self?.conclude() }
    }

    /// What is left has no window within reach: it is closed, or on a desktop macOS keeps out
    /// of reach. It follows when it comes up, or when the user goes to where it is.
    private func follow() {
        guard let run, !run.isFollowing else { return }
        self.run?.isFollowing = true
        isFollowing = true
        show(Headline(title: "\(run.used.count) of \(run.total) windows of \(run.name) are in place.",
                      detail: reachesEveryDesktop ? "The others are closed. They follow as they come up."
                          : "The others are on another desktop, or closed. Go to their desktop and they follow."), staying: true)
        let stop = world.system.watch { [weak self] in
            Task { @MainActor in self?.desktopChanged() }
        }
        runWatch = stop
        runEnd = context.after(world.patience) { [weak self] in self?.finish() }
    }

    private func desktopChanged() {
        guard run != nil else { return }
        // The swipe is still moving: what is within reach is read once it has come to rest.
        runStep?.release()
        runStep = context.after(world.swipe) { [weak self] in self?.step() }
    }

    private func finish() {
        guard let run else { return }
        endRun()
        let placed = run.used.count
        var detail = placed == run.total ? Self.count(placed, "window") + "." : "\(placed) of \(Self.count(run.total, "window")). The others were not within reach."
        if !run.missing.isEmpty { detail = "\(placed) of \(Self.count(run.total, "window")). \(Self.list(run.missing)) \(run.missing.count == 1 ? "is" : "are") not on this Mac." }
        if !run.isExact { detail += " Placed by proportion: it was saved on another desk." }
        let returned = run.sent.filter { world.system.desktop(of: $0.key) == $0.value }, strays = run.strays.union(run.sent.keys).subtracting(returned.keys)
        if !returned.isEmpty { detail += returned.count == 1 ? " 1 went back to its desktop." : " \(returned.count) went back to their desktops." }
        if !strays.isEmpty {
            detail += " \(strays.count) \(strays.count == 1 ? "stays" : "stay") on another desktop" + (strays.isSubset(of: run.bound) ? ": macOS moves an app's windows only together." : ".")
        }
        if !run.asleep.isEmpty { detail += " \(run.asleep.count) \(run.asleep.count == 1 ? "stays" : "stay") minimized, on a desktop out of sight." }
        let isWhole = placed == run.total && strays.isEmpty && run.asleep.isEmpty
        say(Headline(title: isWhole ? "\(run.name) is in place." : "\(run.name) is in place as far as it goes.", detail: detail, isAlert: placed == 0))
        if placed > 0 { context.host.acknowledge() }
    }

    private func endRun() {
        runHold?.release()
    }

    /// Called when the hold of the run is released, by its end or by the module being switched off.
    private func dropRun() {
        runStep?.release()
        runEnd?.release()
        runWatch?()
        (runHold, runStep, runEnd, runWatch, run) = (nil, nil, nil, nil, nil)
        arranging = nil
        isFollowing = false
    }

    /// "Mail", "Mail and Notes", "Mail, Notes and Xcode".
    static func list(_ names: [String]) -> String {
        names.count < 2 ? names.first ?? "" : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }

    // MARK: Permission and notices

    /// Brings up macOS's question, or the page where the answer is given.
    func askForAccess() {
        world.system.askForAccess()
    }

    private func refuse() {
        isAllowed = false
        world.system.askForAccess()
        say(Headline(title: "macOS keeps the windows to itself.", detail: "Allow Forcequitter under Privacy & Security › Accessibility.", isAlert: true))
    }

    func showShortcuts() {
        context.host.showShortcuts()
    }

    /// In the panel while it is open, and as an announcement otherwise: a shortcut is pressed
    /// with the panel closed.
    private func say(_ headline: Headline) {
        if isOnScreen { show(headline) } else { context.host.announce(headline.title, detail: headline.detail, isAlert: headline.isAlert) }
    }

    /// - Parameter staying: Says that something is still under way, and stays until that ends.
    private func show(_ headline: Headline, staying: Bool = false) {
        notice = headline
        noticeEnd?.release()
        noticeEnd = staying ? nil : context.after(headline.isAlert || headline.offer != nil ? 8 : 5) { [weak self] in self?.notice = nil }
    }

    private func clearNotice() {
        noticeEnd?.release()
        noticeEnd = nil
        notice = nil
    }
}

extension Tile {
    /// The place drawn as the part of a display it takes, for lists of commands and shortcuts.
    var icon: Command.Icon {
        .share(share(isUpright: false) ?? CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6))
    }
}
