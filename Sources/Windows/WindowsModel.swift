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
        case profiles, places

        var title: String {
            self == .profiles ? "Profiles" : "Places"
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
        /// How long the displays have to keep still before a desk counts as there: they come up
        /// one after the other, and macOS moves windows about meanwhile.
        var settle: TimeInterval = 3
    }

    /// Where a single window can be sent.
    enum Place: Hashable {
        case tile(Tile)
        /// The same part of another display, so many further on.
        case display(Int)
    }

    /// One desktop of a profile, as a picture shows it.
    struct Sheet: Identifiable {
        let id: Int
        let desk: Desk
        /// The name of the desktop. Nil where the profile does not know it.
        let desktop: String?
        /// Its windows from the front to the back, each with its place in the profile.
        var windows: [(index: Int, placement: Placement, frame: CGRect)] = []
    }

    /// Where the windows were before a profile moved them.
    private struct Former {
        let profile: Profile.ID?
        let name: String
        let desk: String
        let entries: [Arrangement.Entry]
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
    /// The place the pointer is on. The map shows where it would lead.
    var pointed: Place?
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
    /// The way back from the last profile.
    private var former: Former?
    /// The desktops in the order one swipes through them, by name.
    private var desktops: [String] = []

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
    @ObservationIgnored private var arrangement: Arrangement?
    /// Where apps are, for the icons in the pictures of profiles.
    @ObservationIgnored private var paths: [String: String] = [:]
    /// The desk the windows were last at rest on, while a profile waits for one to come back.
    @ObservationIgnored private var desk = ""
    @ObservationIgnored private var deskWatch: Hold?
    @ObservationIgnored private var deskRest: Hold?
    @ObservationIgnored private var arrivalWatch: Hold?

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
            context.shortcut("windows.\(tile.rawValue)", "Window: \(tile.title.lowercased())", icon: tile.icon, fallback: keys) { [weak self] in self?.sendFront(to: .tile(tile)) }
        }
        context.shortcut("windows.next", "Window: next display", icon: .symbol("arrow.right.to.line"), fallback: .controlOption(124, "→", command: true)) { [weak self] in
            self?.sendFront(to: .display(1))
        }
        context.shortcut("windows.previous", "Window: previous display", icon: .symbol("arrow.left.to.line"), fallback: .controlOption(123, "←", command: true)) { [weak self] in
            self?.sendFront(to: .display(-1))
        }
        context.shortcut("windows.back", "Window: back where it was", icon: .symbol("arrow.uturn.backward"), fallback: .controlOption(51, "⌫")) { [weak self] in
            self?.takeBackFront()
        }
        offerProfiles()
        followDesk()
    }

    /// Follows the windows only while they can be seen. macOS says when a desktop or an app
    /// comes or goes; nothing is polled.
    public func attention(_ isOnScreen: Bool) {
        self.isOnScreen = isOnScreen
        guard isOnScreen else {
            watching?.release()
            watching = nil
            pointed = nil
            // A profile that is still on its way says how it went once it is there.
            if arrangement == nil { clearNotice() }
            return
        }
        look()
        guard watching == nil else { return }
        let stop = world.system.watch(.reach) { [weak self] in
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
        let setup = world.system.setup(), desktops = world.system.desktops().map(\.name)
        if setup != self.setup { self.setup = setup }
        if desktops != self.desktops { self.desktops = desktops }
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

    /// What a profile holds, desktop by desktop: those of the main display first, in the order
    /// one swipes through them.
    func sheets(of profile: Profile) -> [Sheet] {
        let (placements, isExact) = picture(of: profile)
        var sheets: [Sheet] = [], everywhere: [(desk: Desk, window: (Int, Placement, CGRect))] = []
        for (index, placement) in placements.enumerated() {
            guard let frame = Arranger.frame(for: placement, in: setup), let desk = setup.desk(for: frame) else { continue }
            // On another desk the desktops belong to other displays.
            guard isExact, let desktop = placement.desktop else {
                everywhere.append((desk, (index, placement, frame)))
                continue
            }
            let sheet = sheets.firstIndex { $0.desk == desk && $0.desktop == desktop } ?? sheets.endIndex
            if sheet == sheets.endIndex { sheets.append(Sheet(id: sheet, desk: desk, desktop: desktop)) }
            sheets[sheet].windows.append((index, placement, frame))
        }
        // A window without a desktop of its own shows on each one of its display.
        for (desk, window) in everywhere {
            if !sheets.contains(where: { $0.desk == desk }) { sheets.append(Sheet(id: sheets.endIndex, desk: desk, desktop: nil)) }
            for sheet in sheets.indices where sheets[sheet].desk == desk { sheets[sheet].windows.append(window) }
        }
        func rank(_ sheet: Sheet) -> (Int, Int, Int) {
            (setup.desks.firstIndex(of: sheet.desk) ?? 0, sheet.desktop.flatMap { desktops.firstIndex(of: $0) } ?? desktops.count, sheet.id)
        }
        return sheets.sorted { rank($0) < rank($1) }
    }

    /// Where an app is on this Mac, for its icon. Asked once.
    func path(of app: String) -> String {
        if let known = paths[app] { return known }
        let path = world.system.path(of: app) ?? ""
        paths[app] = path
        return path
    }

    /// Where a place would take the window it is for.
    func destination(of place: Place) -> CGRect? {
        target.flatMap { destination(of: place, for: $0) }
    }

    /// The keys a place has right now, as they are written.
    func keys(of place: Place) -> String? {
        context.host.shortcuts.label(Self.shortcut(of: place))
    }

    private static func shortcut(of place: Place) -> String {
        switch place {
        case .tile(let tile): "windows.\(tile.rawValue)"
        case .display(let step): step > 0 ? "windows.next" : "windows.previous"
        }
    }

    static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    // MARK: Single windows

    func pick(_ ticket: Int?) {
        selected = selected == ticket ? nil : ticket
    }

    /// Sends the picked window, or else the one in front, to a place.
    func send(to place: Place) {
        if let window = target { move(window, to: place) }
    }

    /// The same for the window the user is working in, from a shortcut pressed anywhere.
    func sendFront(to place: Place) {
        if let window = front() { move(window, to: place) }
    }

    private func destination(of place: Place, for window: OpenWindow) -> CGRect? {
        guard let desk = setup.desk(for: window.frame) else { return nil }
        switch place {
        case .tile(let tile): return tile.next(in: desk.visible, window: window.frame)
        case .display(let step): return setup.desk(after: desk, step: step).map { Arranger.hop(window.frame, from: desk, to: $0) }
        }
    }

    /// Puts the window the user is working in back where it was before it was sent to a place.
    func takeBackFront() {
        guard let window = front() else { return }
        // A profile may have been the last to move it.
        let former = former?.entries.first { $0.ticket == window.ticket }.flatMap { Arranger.frame(for: $0.placement, in: setup) }
        guard let origin = origins[window.ticket]?.from ?? former, !Arranger.isSame(origin, window.frame) else {
            return context.host.announce("\(window.appName) is where you put it.", detail: "There is no place to take it back from.")
        }
        guard world.system.move(window.ticket, to: origin) else { return }
        origins[window.ticket] = nil
        if let index = windows.firstIndex(where: { $0.ticket == window.ticket }) { windows[index].frame = origin }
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

    private func move(_ window: OpenWindow, to place: Place) {
        guard let frame = destination(of: place, for: window) else { return }
        guard world.system.move(window.ticket, to: frame) else {
            return say(Headline(title: "\(window.appName) keeps its window where it is.", detail: "It did not take the move.", isAlert: true))
        }
        // The way back leads to where the window was before the first of several places in a
        // row. A window the user moved by hand since then starts anew from where it is now.
        if let origin = origins[window.ticket], Arranger.isSame(origin.to, window.frame) {
            origins[window.ticket] = (origin.from, frame)
        } else {
            origins[window.ticket] = (window.frame, frame)
        }
        // Shown at once where it was sent; the look right after says where it really came to rest.
        if let index = windows.firstIndex(where: { $0.ticket == window.ticket }) { windows[index].frame = frame }
        if isOnScreen { look() }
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
            let text = Self.contents(variant.placements) + (away > 0 && Self.desktops(of: variant.placements) < 2 ? " on every desktop, for this desk." : ", for this desk.")
            draft = ""
            guard let index = profiles.firstIndex(where: { Self.isSame($0.name, name) }) else {
                profiles.append(Profile(name: name, variants: [setup.key: variant]))
                persist()
                show(Headline(title: "\(name) is kept.", detail: text))
                return context.host.acknowledge()
            }
            replace(variant, in: profiles[index], "\(profiles[index].name) is kept.", text)
        }
    }

    /// Keeps the windows at one press and asks what to call them afterwards.
    func keepNow() {
        let name = (1...).lazy.map { "Profile \($0)" }.first { name in !self.profiles.contains { Self.isSame($0.name, name) } } ?? ""
        capture { [weak self] variant, _ in
            guard let self else { return }
            let profile = Profile(name: name, variants: [setup.key: variant])
            profiles.append(profile)
            persist()
            clearNotice()
            // The name it has is one nobody would choose: the field starts empty for a better one.
            (picked, renaming, draft) = (profile.id, profile.id, "")
            context.host.acknowledge()
        }
    }

    /// Adds the windows of the desktop in front to what a profile already holds for this desk
    /// setup: the way to a profile that spans several desktops where macOS hands out one at a time.
    func add(to profile: Profile) {
        capture { [weak self] fresh, _ in
            guard let self, let profile = profiles.first(where: { $0.id == profile.id }) else { return }
            var variant = profile.variants[setup.key] ?? Profile.Variant(setup: setup.title, placements: [], savedAt: world.now())
            // A window that is in the picture already takes its new place; the others join at the back.
            for placement in fresh.placements {
                if let old = variant.placements.firstIndex(where: { $0.app == placement.app && $0.title == placement.title }) {
                    variant.placements[old] = placement
                } else {
                    variant.placements.append(placement)
                }
            }
            variant.savedAt = world.now()
            replace(variant, in: profile, "\(profile.name) holds this desktop too.", Self.contents(variant.placements) + " in all.")
        }
    }

    /// Takes a window out of a profile. The window itself stays where it is.
    func leaveOut(_ index: Int, of profile: Profile) {
        guard var variant = profile.variants[setup.key], variant.placements.indices.contains(index) else { return }
        let placement = variant.placements.remove(at: index)
        // A profile without a window is none.
        guard !variant.placements.isEmpty || profile.variants.count > 1 else { return remove(profile) }
        replace(variant.placements.isEmpty ? nil : variant, in: profile, "\(placement.appName) is left out.", "\(profile.name) no longer moves that window.")
    }

    /// Gives a profile another picture for the desk at hand, and says so with the way back.
    private func replace(_ variant: Profile.Variant?, in profile: Profile, _ title: String, _ detail: String) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        let key = setup.key, old = profiles[index].variants[key]
        var variant = variant
        variant?.comesBack = old?.comesBack
        profiles[index].variants[key] = variant
        persist()
        show(Headline(title: title, detail: detail, offer: .init("Undo") { [weak self] in
            guard let self, let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
            profiles[index].variants[key] = old
            persist()
            clearNotice()
        }))
        context.host.acknowledge()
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
        if arranging == profile.id { stopArranging() }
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
        followDesk()
    }

    /// Every profile can have keys of its own; none has any until the user gives it some.
    private func offerProfiles() {
        offered.forEach { $0.release() }
        offered = profiles.map { profile in
            context.shortcut(Self.shortcut(of: profile), "Arrange: \(profile.name)", icon: .symbol("rectangle.3.group")) { [weak self] in
                guard let self, let profile = profiles.first(where: { $0.id == profile.id }) else { return }
                arrange(profile)
            }
        }
    }

    private static func shortcut(of profile: Profile) -> String { "windows.profile.\(profile.id.uuidString)" }

    /// The keys that put a profile in place, as they are written. Nil if it has none.
    func keys(of profile: Profile) -> String? {
        context.host.shortcuts.label(Self.shortcut(of: profile))
    }

    /// The next keys that are pressed become those of the profile.
    func isWaitingForKeys(of profile: Profile) -> Bool {
        context.host.shortcuts.recording == Self.shortcut(of: profile)
    }

    func askForKeys(of profile: Profile) {
        context.host.shortcuts.record(isWaitingForKeys(of: profile) ? nil : Self.shortcut(of: profile))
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
        arrange(profile, .press)
    }

    private func arrange(_ profile: Profile, _ cause: Arrangement.Cause) {
        guard world.system.isAllowed else {
            if cause == .press { refuse() }
            return
        }
        setup = world.system.setup()
        guard let (variant, isExact) = profile.variant(for: setup), !variant.placements.isEmpty else { return }
        begin(Arrangement(cause, profile.name, variant.placements.map { .init(placement: $0) }, isExact: isExact, world: world, context: context,
                          onNews: { [weak self] in self?.hear($0, of: profile.name) }, onEnd: { [weak self] in self?.end($0) }), of: profile.id)
    }

    /// Whether a profile was the last to move the windows: then its row leads back as well.
    func canTakeBack(_ profile: Profile) -> Bool {
        former?.profile == profile.id && arrangement == nil
    }

    /// Whether there is a way back at all.
    var canTakeBack: Bool { former != nil && arrangement == nil }

    /// Puts the windows back where they were before the last profile moved them.
    func takeBack() {
        guard let former else { return }
        guard world.system.isAllowed else { return refuse() }
        setup = world.system.setup()
        begin(Arrangement(.undo, former.name, former.entries, isExact: setup.key == former.desk, world: world, context: context,
                          onNews: { [weak self] in self?.hear($0, of: former.name) }, onEnd: { [weak self] in self?.end($0) }), of: nil)
    }

    private func begin(_ next: Arrangement, of profile: Profile.ID?) {
        // One that is still on its way gives way without a word: the next one has the say.
        let last = arrangement
        arrangement = nil
        last?.stop()
        isFollowing = false
        arrangement = next
        arranging = profile
        next.start()
    }

    /// Ends what is under way and says how far it got.
    func stopArranging() {
        arrangement?.stop()
    }

    private func hear(_ news: Arrangement.News, of name: String) {
        switch news {
        case .opening(let apps):
            show(Headline(title: "Opening \(Self.list(apps)).", detail: "Their windows go to their places as they come up."), staying: true)
        case .moved:
            if isOnScreen { look() }
        case .following(let placed):
            isFollowing = true
            show(Headline(title: "\(placed) of \(arrangement?.total ?? placed) windows of \(name) are in place.",
                          detail: reachesEveryDesktop ? "The others are closed. They follow as they come up."
                              : "The others are on another desktop, or closed. Go to their desktop and they follow."), staying: true)
        }
    }

    private func end(_ outcome: Arrangement.Outcome?) {
        // The way back leads to where the windows were before something moved. A profile that
        // found everything in place already, pressed twice for instance, leaves it as it is.
        if let outcome {
            if outcome.cause == .undo { former = nil } else if outcome.hasMoved, !outcome.former.isEmpty {
                former = Former(profile: arranging, name: outcome.name, desk: outcome.desk, entries: outcome.former)
            }
        }
        // One that gave way to the next leaves nothing but that.
        guard arrangement != nil else { return }
        arrangement = nil
        arranging = nil
        isFollowing = false
        guard let outcome else { return }
        // Nobody asked for one that came by itself: without a window to move there is nothing to say.
        guard outcome.cause != .desk || outcome.placed > 0 else { return }
        let title = switch (outcome.cause, outcome.isWhole) {
        case (.undo, true): "Everything is back where it was."
        case (.undo, false): "Back where it was, as far as it goes."
        case (_, true): "\(outcome.name) is in place."
        case (_, false): "\(outcome.name) is in place as far as it goes."
        }
        say(Headline(title: title, detail: Self.account(of: outcome), isAlert: outcome.placed == 0, offer: former == nil ? nil : .init("Undo") { [weak self] in self?.takeBack() }))
        guard outcome.placed > 0 else { return }
        if outcome.cause == .desk { context.host.flash() } else { context.host.acknowledge() }
    }

    /// How many windows went to their places, and the one thing about it that is most worth knowing.
    static func account(of outcome: Arrangement.Outcome) -> String {
        let count = (outcome.cause == .desk ? "This desk is back: " : "")
            + (outcome.placed == outcome.total ? count(outcome.placed, "window") : "\(outcome.placed) of \(count(outcome.total, "window"))")
        if !outcome.missing.isEmpty { return "\(count). \(list(outcome.missing)) \(outcome.missing.count == 1 ? "is" : "are") not on this Mac." }
        if outcome.placed < outcome.total { return "\(count). The others were not within reach." }
        if outcome.strays > 0 {
            return "\(count). \(outcome.strays) \(outcome.strays == 1 ? "stays" : "stay") on another desktop" + (outcome.isBound ? ": macOS moves whole apps only." : ".")
        }
        if outcome.asleep > 0 { return "\(count). \(outcome.asleep) \(outcome.asleep == 1 ? "stays" : "stay") minimized, on a desktop out of sight." }
        if !outcome.isExact { return "\(count), by proportion: saved on another desk." }
        guard outcome.returned > 0 else { return "\(count)." }
        return "\(count), \(outcome.returned) of them back on \(outcome.returned == 1 ? "its desktop" : "their desktops")."
    }

    // MARK: A desk that comes back

    /// Whether a profile goes into place by itself whenever the desk at hand is back.
    func comesBack(_ profile: Profile) -> Bool {
        profile.variants[setup.key]?.comesBack == true
    }

    /// Only one profile per desk can: a second one would undo the first.
    func setComesBack(_ isOn: Bool, _ profile: Profile) {
        for index in profiles.indices {
            let comesBack = isOn && profiles[index].id == profile.id ? true : nil
            profiles[index].variants[setup.key]?.comesBack = comesBack
        }
        persist()
    }

    /// Listens for the displays only while a profile waits for its desk. macOS says when one
    /// comes or goes; nothing is polled.
    private func followDesk() {
        let isWanted = profiles.contains { $0.variants.values.contains { $0.comesBack == true } }
        guard isWanted != (deskWatch != nil) else { return }
        for hold in [deskWatch, deskRest, arrivalWatch] { hold?.release() }
        (deskWatch, deskRest, arrivalWatch) = (nil, nil, nil)
        guard isWanted else { return }
        desk = world.system.setup().key
        let stop = world.system.watch(.displays) { [weak self] in
            Task { @MainActor in self?.displaysMoved() }
        }
        deskWatch = context.hold("Waits for a desk to come back") { stop() }
    }

    private func displaysMoved() {
        guard deskWatch != nil else { return }
        deskRest?.release()
        deskRest = context.after(world.settle) { [weak self] in self?.deskRests() }
    }

    /// The displays have kept still for a moment. Only a desk that was gone in between is back:
    /// a display that blinks, or the Dock on another side, moves nobody's windows.
    private func deskRests() {
        guard world.system.isAttended else { return waitForSomebody() }
        let setup = world.system.setup()
        guard !setup.desks.isEmpty, setup.key != desk else { return }
        desk = setup.key
        // The user may have been faster, and put a profile in place by hand.
        guard arrangement?.desk != setup.key, let profile = profiles.first(where: { $0.variants[setup.key]?.comesBack == true }) else { return }
        arrange(profile, .desk)
    }

    /// Nobody is at the Mac: the displays are off or the screen is locked, and macOS hands out no
    /// window. Whatever is connected then counts once somebody is back.
    private func waitForSomebody() {
        guard arrivalWatch == nil else { return }
        let stop = world.system.watch(.arrival) { [weak self] in
            Task { @MainActor in
                guard let self, self.arrivalWatch != nil, self.world.system.isAttended else { return }
                self.arrivalWatch?.release()
                self.arrivalWatch = nil
                self.displaysMoved()
            }
        }
        arrivalWatch = context.hold("Waits until the screen is unlocked") { stop() }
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
        if isOnScreen { show(headline) } else { context.host.announce(headline) }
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
