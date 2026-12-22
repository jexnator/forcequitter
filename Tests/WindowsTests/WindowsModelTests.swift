import ForcequitterKit
import Foundation
import Testing
@testable import ModuleKit
@testable import Windows
@testable import WindowsCore

private let wide = Desk(identity: DeskIdentity(vendor: 1, model: 34, serial: 7), name: "Wide", frame: CGRect(x: 0, y: 0, width: 3440, height: 1440),
                        visible: CGRect(x: 0, y: 25, width: 3440, height: 1415), isMain: true)
private let lid = Desk(identity: DeskIdentity(vendor: 2, model: 14, serial: 0), name: "Lid", frame: CGRect(x: 3440, y: 458, width: 1512, height: 982),
                       visible: CGRect(x: 3440, y: 496, width: 1512, height: 944))

/// The lid on its own, away from the desk.
private let alone = Desk(identity: lid.identity, name: "Lid", frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visible: CGRect(x: 0, y: 38, width: 1512, height: 944), isMain: true)

private func window(_ ticket: Int, _ app: String, _ title: String, _ frame: CGRect, isMinimized: Bool = false) -> OpenWindow {
    OpenWindow(ticket: ticket, app: app, appName: app.capitalized, title: title, frame: frame, isMinimized: isMinimized)
}

/// The windows the tests look at, each time afresh.
private extension WindowSystem {
    func windows() -> [OpenWindow] { windows(everywhere: false) }
}

/// A desk that exists only here, with a record of what was asked of it.
private final class Office: WindowSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var allowed = true
    private var desks = [wide, lid]
    /// Every window there is, from the front to the back.
    private var all = [
        window(1, "safari", "Release notes", CGRect(x: 0, y: 25, width: 1147, height: 1415)),
        window(2, "terminal", "build", CGRect(x: 1147, y: 25, width: 1146, height: 707)),
        window(3, "notes", "Ideas", CGRect(x: 3440, y: 496, width: 1512, height: 944)),
        window(4, "music", "Listen Now", CGRect(x: 3700, y: 640, width: 900, height: 620), isMinimized: true),
    ]
    /// Windows on a desktop that is not in front.
    private var away: Set<Int> = []
    /// Whether this desk hands out the windows of desktops that are not in front, as a Mac of today does.
    private var reaches = false
    /// Apps that can be started, with the windows they bring up one after the other.
    private var shelf: [String: [OpenWindow]] = [:]
    private var coming: [OpenWindow] = []
    private var running: Set<String> = ["safari", "terminal", "notes", "music"]
    private var watchers: [Int: (what: Attention, tell: @Sendable () -> Void)] = [:]
    private var attended = true
    private var fixed: Set<Int> = []
    private var record: [String] = []
    private var requests = 0
    /// The desktops of this desk, where it says them, and the one each window is on.
    private var rows: [Desktop] = []
    private var places: [Int: String] = [:]
    /// Apps the user tied to a desktop.
    private var tied: Set<String> = []
    /// How often it is asked where a window is before one that was brought over has arrived.
    /// Nil: it never does.
    private var delay: Int? = 0
    private var underWay: [Int: (desktop: String, left: Int)] = [:]

    var events: [String] { lock.withLock { record } }
    var watchCount: Int { lock.withLock { watchers.count } }
    func isWatched(for what: Attention) -> Bool { lock.withLock { watchers.values.contains { $0.what == what } } }
    var asked: Int { lock.withLock { requests } }

    func frame(_ ticket: Int) -> CGRect? { lock.withLock { all.first { $0.ticket == ticket }?.frame } }
    func isMinimized(_ ticket: Int) -> Bool? { lock.withLock { all.first { $0.ticket == ticket }?.isMinimized } }
    func forget() { lock.withLock { record = [] } }
    func shut() { lock.withLock { allowed = false } }
    func fix(_ ticket: Int) { lock.withLock { _ = fixed.insert(ticket) } }
    func reachEveryDesktop() { lock.withLock { reaches = true } }
    func unplug() { lock.withLock { desks = [wide] } }
    func place(_ ticket: Int) -> String? { lock.withLock { places[ticket] } }
    func tie(_ app: String) { lock.withLock { _ = tied.insert(app) } }
    func dawdle(_ delay: Int?) { lock.withLock { self.delay = delay } }
    /// Takes a desktop away; its windows go to the one in front.
    func drop(_ desktop: String) {
        lock.withLock {
            rows.removeAll { $0.name == desktop }
            for (ticket, place) in places where place == desktop { places[ticket] = "one" }
        }
    }

    /// Lays this desk out over desktops: "one" is in front and "two" and "three" beside it on
    /// the wide display, "lid" is the only one of the other.
    func spread(_ places: [Int: String]) {
        lock.withLock {
            reaches = true
            rows = [("one", "wide", true), ("two", "wide", false), ("three", "wide", false), ("lid", "lid", true)].map { Desktop(name: $0.0, display: $0.1, isInFront: $0.2) }
            self.places = places
        }
    }

    /// Call with the lock held.
    private func isHidden(_ ticket: Int) -> Bool {
        rows.isEmpty ? away.contains(ticket) : places[ticket].map { place in !rows.contains { $0.name == place && $0.isInFront } } ?? false
    }
    func stock(_ app: String, _ windows: [OpenWindow]) { lock.withLock { shelf[app] = windows } }

    /// Throws every window on a heap in the corner, and brings back what was minimized.
    func scatter() {
        lock.withLock {
            for index in all.indices {
                all[index].frame = CGRect(x: 40, y: 60, width: 500, height: 400)
                all[index].isMinimized = false
            }
        }
    }

    /// Takes an app off this Mac: it cannot be started any more.
    func uninstall(_ app: String) {
        lock.withLock {
            all.removeAll { $0.app == app }
            running.remove(app)
            shelf[app] = nil
        }
    }

    /// Quits an app: its windows are gone.
    func quit(_ app: String) {
        lock.withLock {
            shelf[app] = all.filter { $0.app == app }
            all.removeAll { $0.app == app }
            running.remove(app)
        }
    }

    /// Puts windows on another desktop without a word, as if they had always been there.
    func hide(_ tickets: Int...) { lock.withLock { away.formUnion(tickets) } }

    /// Brings windows back to the desktop in front, as quietly as they left.
    func bring(_ tickets: Int...) { lock.withLock { away.subtract(tickets) } }

    /// The user goes to the other desktop: what was there is in front, and macOS says so.
    func swipe() {
        lock.withLock {
            away = Set(all.map(\.ticket)).subtracting(away)
        }
        tell(.reach)
    }

    private func tell(_ what: Attention) {
        lock.withLock { watchers.values.filter { $0.what == what }.map(\.tell) }.forEach { $0() }
    }

    /// The user takes the Mac away from the desk, or comes back to it. macOS says so, more than once.
    func dock(_ isDocked: Bool) {
        lock.withLock { desks = isDocked ? [wide, lid] : [alone] }
        for what in [Attention.displays, .reach, .displays, .displays] { tell(what) }
    }

    /// The user locks the screen or walks away; comes back and unlocks it.
    func leave() { lock.withLock { attended = false } }
    func arrive() {
        lock.withLock { attended = true }
        tell(.arrival)
    }

    /// Lays a window elsewhere by hand, or calls it something else.
    func change(_ ticket: Int, title: String? = nil, frame: CGRect? = nil) {
        lock.withLock {
            guard let index = all.firstIndex(where: { $0.ticket == ticket }) else { return }
            if let title { all[index].title = title }
            if let frame { all[index].frame = frame }
        }
    }

    var isAllowed: Bool { lock.withLock { allowed } }
    func askForAccess() { lock.withLock { requests += 1 } }
    func setup() -> Setup { Setup(lock.withLock { desks }) }

    var reachesEveryDesktop: Bool { lock.withLock { reaches } }

    func windows(everywhere: Bool) -> [OpenWindow] {
        lock.withLock {
            // A started app brings up one more window with every look.
            if !coming.isEmpty { all.append(coming.removeFirst()) }
            let front = all.filter { !isHidden($0.ticket) }
            guard everywhere, reaches else { return front }
            // What is on another desktop comes after what is in front, and says where it is.
            return (front + all.filter { isHidden($0.ticket) }).map { window in
                var window = window
                window.isAway = isHidden(window.ticket)
                window.desktop = rows.isEmpty ? nil : places[window.ticket]
                return window
            }
        }
    }

    func front() -> OpenWindow? { lock.withLock { all.first { !away.contains($0.ticket) && !$0.isMinimized } } }

    func move(_ ticket: Int, to frame: CGRect) -> Bool {
        lock.withLock {
            guard let index = all.firstIndex(where: { $0.ticket == ticket }), !fixed.contains(ticket) else { return false }
            all[index].frame = frame
            record.append("move \(ticket)")
            // On another display it lands on the desktop in front there.
            let display = frame.midX < 3440 ? "wide" : "lid"
            if let place = places[ticket], rows.first(where: { $0.name == place })?.display != display { places[ticket] = rows.first { $0.display == display && $0.isInFront }?.name }
            return true
        }
    }

    func setMinimized(_ isMinimized: Bool, _ ticket: Int) -> Bool {
        lock.withLock {
            guard let index = all.firstIndex(where: { $0.ticket == ticket }) else { return false }
            all[index].isMinimized = isMinimized
            record.append("\(isMinimized ? "minimize" : "restore") \(ticket)")
            return true
        }
    }

    func raise(_ ticket: Int) { lock.withLock { record.append("raise \(ticket)") } }

    var bringsApps: Bool { lock.withLock { !rows.isEmpty } }
    func desktops() -> [Desktop] { lock.withLock { rows } }

    func desktop(of ticket: Int) -> String? {
        lock.withLock {
            guard !rows.isEmpty else { return nil }
            if let way = underWay[ticket] {
                underWay[ticket] = way.left > 1 ? (way.desktop, way.left - 1) : nil
                if way.left <= 1 { places[ticket] = way.desktop }
            }
            return places[ticket]
        }
    }

    func bring(appOf ticket: Int, to desktop: String) -> Bool {
        lock.withLock {
            guard let app = all.first(where: { $0.ticket == ticket })?.app, !tied.contains(app), rows.contains(where: { $0.name == desktop }) else { return false }
            record.append("bring \(app) to \(desktop)")
            // All of its windows go, whether anybody asked for them or not.
            for window in all where window.app == app && places[window.ticket] != nil {
                guard let delay else { continue }
                if delay == 0 { places[window.ticket] = desktop } else { underWay[window.ticket] = (desktop, delay) }
            }
            return true
        }
    }

    func isRunning(_ app: String) -> Bool { lock.withLock { running.contains(app) } }
    func path(of app: String) -> String? { "/Applications/\(app.capitalized).app" }

    func open(_ app: String) async -> Bool {
        lock.withLock {
            record.append("open \(app)")
            guard let windows = shelf[app] else { return false }
            running.insert(app)
            coming += windows
            return true
        }
    }

    var isAttended: Bool { lock.withLock { attended } }

    func watch(_ what: Attention, _ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let id = lock.withLock {
            let id = (watchers.keys.max() ?? 0) + 1
            watchers[id] = (what, onChange)
            return id
        }
        return { self.lock.withLock { _ = self.watchers.removeValue(forKey: id) } }
    }
}

@MainActor
@Suite(.serialized)
struct WindowsModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func model(_ office: Office, patience: TimeInterval = 5) -> (WindowsModel, ModuleContext, () -> [Headline]) {
        final class Log: @unchecked Sendable { var said: [Headline] = [] }
        let log = Log(), context = ModuleContext(host: ModuleHost(root: .off), directory: directory, pulse: Pulse(), name: "Windows")
        context.host.onAnnounce = { log.said.append($0) }
        let world = WindowsModel.World(system: office, pace: 0.01, launch: 2, calm: 0.04, patience: patience, swipe: 0.01, arrival: 0.2, settle: 0.03)
        return (WindowsModel(context: context, world: world), context, { log.said })
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// What the headline says once windows have moved: with the way back.
    private func done(_ title: String, _ detail: String) -> Headline {
        Headline(title: title, detail: detail, offer: .init("Undo") {})
    }

    /// Keeps the windows under a name and waits for the picture, which is taken off the main thread.
    private func keep(_ model: WindowsModel, as name: String) async {
        model.keep(as: name)
        await settle { !model.isCapturing }
    }

    @Test func nothingRunsUntilSomebodyLooks() async {
        let office = Office(), (model, context, _) = model(office)
        model.start()
        // Eighteen shortcuts on offer, each with keys of its own, and nothing that listens or ticks.
        let entries = context.host.shortcuts.entries
        #expect(entries.count == 18 && entries.allSatisfy { $0.group == "Windows" && $0.missed == nil })
        #expect(entries.prefix(2).map(\.title) == ["Window: left half", "Window: right half"] && entries.prefix(2).map(\.shortcut?.label) == ["⌃⌥←", "⌃⌥→"])
        #expect(entries.suffix(3).map(\.shortcut?.label) == ["⌃⌥⌘→", "⌃⌥⌘←", "⌃⌥⌫"] && Set(entries.compactMap(\.shortcut?.label)).count == 18)
        #expect(office.watchCount == 0 && context.notes.isEmpty && model.windows.isEmpty)

        model.attention(true)
        await settle { model.windows.count == 4 }
        #expect(model.windows.map(\.ticket) == [1, 2, 3, 4] && model.setup.title == "Wide + Lid" && model.isAllowed)
        #expect(context.notes == ["Follows which windows are within reach"] && office.watchCount == 1)
        model.attention(true)
        #expect(office.watchCount == 1, "looking again is not listening twice")
        // The user goes to another desktop: macOS says so, and what is within reach is read again.
        office.hide(1, 2)
        office.swipe()
        await settle { model.windows.count == 2 }
        #expect(model.windows.map(\.ticket) == [1, 2])
        model.attention(false)
        #expect(office.watchCount == 0 && context.notes.isEmpty)
        context.revoke()
        #expect(context.isClear && context.host.shortcuts.entries.isEmpty)
    }

    @Test func theWindowsAreKeptUnderANameForTheDeskAtHand() async throws {
        let office = Office(), (model, context, _) = model(office)
        model.start()
        model.attention(true)
        #expect(model.headline == Headline(title: "Keep your windows as they are.", detail: "One press brings them back, apps and all."))
        #expect(model.isSearchable && model.prompt == "A name for the windows as they are" && model.actions.map(\.isEnabled) == [true])
        // Typing a name and pressing Return keeps them.
        model.query = "  Work "
        #expect(model.actions.map(\.label) == ["Keep the windows as Work"])
        try #require(model.actions.first).run()
        #expect(model.isCapturing && model.actions.map(\.isEnabled) == [false], "one picture at a time")
        await settle { !model.isCapturing }
        let work = try #require(model.profiles.first)
        #expect(work.name == "Work" && model.query.isEmpty && model.headline == Headline(title: "Work is kept.", detail: "4 windows in 4 apps, for this desk."))
        #expect(work.variants.keys.map { $0 } == [model.setup.key] && work.variants.values.first?.placements.map(\.app) == ["safari", "terminal", "notes", "music"])
        #expect(context.host.shortcuts.entries.last?.title == "Arrange: Work" && context.host.shortcuts.entries.last?.shortcut == nil)

        // The same name again, however it is written, is a new picture for the same profile.
        office.quit("music")
        model.query = "work"
        #expect(model.actions.map(\.label) == ["Take the windows as they are for Work"])
        await keep(model, as: "work")
        #expect(model.profiles.count == 1 && model.profiles[0].variants.count == 1 && model.picture(of: model.profiles[0]).placements.count == 3)
        // On another desk the profile gets a second picture, and the first one stays.
        office.unplug()
        await keep(model, as: "Work")
        #expect(model.profiles[0].variants.count == 2 && model.picture(of: model.profiles[0]).isExact && model.setup.title == "Wide")

        // What is kept is there the next time the app starts.
        let (later, _, _) = self.model(office)
        #expect(later.profiles.map(\.id) == model.profiles.map(\.id) && later.profiles[0].variants.mapValues(\.placements) == model.profiles[0].variants.mapValues(\.placements))
        // Without a window there is nothing to keep, and that is said.
        for app in ["safari", "terminal", "notes"] { office.quit(app) }
        await keep(model, as: "Nothing")
        #expect(model.profiles.count == 1 && model.headline == Headline(title: "No window within reach.", detail: "There is nothing to keep on this desktop.", isAlert: true))
    }

    @Test func aProfileSendsEveryWindowBackToItsPlace() async throws {
        let office = Office(), (model, _, _) = model(office)
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let places = [1, 2, 3, 4].map { office.frame($0) }
        office.scatter()
        office.forget()
        let work = try #require(model.profiles.first)
        model.arrange(work)
        #expect(model.arranging == work.id)
        await settle { model.arranging == nil }
        #expect([1, 2, 3, 4].map { office.frame($0) } == places && office.isMinimized(4) == true)
        // Every window moved once, the one that was minimized is minimized again, and they were
        // raised from the back to the front, so that what was in front is in front again.
        #expect(office.events == ["move 1", "move 2", "move 3", "move 4", "minimize 4", "raise 3", "raise 2", "raise 1"])
        #expect(model.headline == done("Work is in place.", "4 windows.") && !model.isFollowing && model.states.isEmpty)

        // On a desk it was not saved on, it goes by proportion, and says so.
        office.unplug()
        office.scatter()
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect(office.frame(1) == places[0] && office.frame(3) == wide.visible, "what filled the second display fills the only one")
        #expect(model.headline.detail == "4 windows, by proportion: saved on another desk.")
        #expect(model.picture(of: work).isExact == false)
    }

    @Test func aProfileHoldsAndPlacesTheWindowsOfEveryDesktop() async throws {
        let office = Office(), (model, _, _) = model(office)
        // A Mac that hands out the windows of desktops that are not in front, and two windows that are there.
        office.reachEveryDesktop()
        office.hide(2, 3)
        model.start()
        model.attention(true)
        await settle { model.windows.count == 2 }
        #expect(model.reachesEveryDesktop && model.windows.map(\.ticket) == [1, 4], "what is shown is what is in front")
        await keep(model, as: "Work")
        let work = try #require(model.profiles.first)
        #expect(model.headline == Headline(title: "Work is kept.", detail: "4 windows in 4 apps on every desktop, for this desk."))
        #expect(model.picture(of: work).placements.map(\.app) == ["safari", "music", "terminal", "notes"] && model.windows.map(\.ticket) == [1, 4])
        let places = [1, 2, 3, 4].map { office.frame($0) }
        office.scatter()
        office.forget()
        model.arrange(work)
        await settle { model.arranging == nil }
        // Every window is back, the two on the other desktop without anybody going there. Only
        // what is in front is raised: raising a window elsewhere could bring its desktop along.
        #expect([1, 2, 3, 4].map { office.frame($0) } == places && office.isMinimized(4) == true)
        #expect(office.events == ["move 1", "move 4", "minimize 4", "move 2", "move 3", "raise 1"])
        #expect(model.headline == done("Work is in place.", "4 windows.") && !model.isFollowing && model.states.isEmpty)

        // A window that is closed is waited for, and nobody is sent to another desktop for it.
        office.quit("notes")
        office.stock("notes", [])
        office.scatter()
        model.arrange(work)
        await settle { model.isFollowing }
        #expect(model.headline == Headline(title: "3 of 4 windows of Work are in place.", detail: "The others are closed. They follow as they come up."))
        #expect(model.states.map(\.title) == ["Work waits for its windows"] && [1, 2].map { office.frame($0) } == Array(places.prefix(2)))
        model.stopArranging()
        #expect(model.arranging == nil && !model.isFollowing)
        // With nothing open anywhere there is nothing to keep, on any desktop.
        for app in ["safari", "terminal", "music"] { office.quit(app) }
        await keep(model, as: "Nothing")
        #expect(model.profiles.count == 1 && model.headline == Headline(title: "No window within reach.", detail: "There is nothing to keep.", isAlert: true))
    }

    @Test func aProfileBringsAppsBackToTheirDesktop() async throws {
        let office = Office(), (model, _, _) = model(office)
        office.spread([1: "one", 2: "two", 3: "lid", 4: "lid"])
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        #expect(model.headline == Headline(title: "Work is kept.", detail: "4 windows in 4 apps on 3 desktops, for this desk."))
        let work = try #require(model.profiles.first), frames = [1, 2, 3, 4].map { office.frame($0) }
        #expect(!model.lacksDesktops(work))
        // The terminal comes over to the desktop in front, and everything lies on a heap.
        office.spread([1: "one", 2: "one", 3: "lid", 4: "lid"])
        office.scatter()
        office.forget()
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect([1, 2, 3, 4].map { office.frame($0) } == frames && [1, 2, 3, 4].map { office.place($0) } == ["one", "two", "lid", "lid"])
        // It is brought once and by itself, and not raised: that would bring its desktop to the front.
        #expect(office.events.filter { $0.hasPrefix("bring") } == ["bring terminal to two"] && office.events.filter { $0.hasPrefix("raise") } == ["raise 3", "raise 1"])
        #expect(model.headline == done("Work is in place.", "4 windows, 1 of them back on its desktop."))

        // Everything where it belongs: no app goes anywhere.
        office.forget()
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect(!office.events.contains { $0.hasPrefix("bring") } && model.headline.detail == "4 windows.")

        // A window that takes its time is waited for before anything is said, and not raised on its way.
        office.spread([1: "one", 2: "one", 3: "lid", 4: "lid"])
        office.dawdle(4)
        office.forget()
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect(office.place(2) == "two" && !office.events.contains("raise 2") && model.headline.detail == "4 windows, 1 of them back on its desktop.")
        // One that never arrives, although macOS took the order, is not said to be there.
        office.spread([1: "one", 2: "one", 3: "lid", 4: "lid"])
        office.dawdle(nil)
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect(office.place(2) == "one" && model.headline == done("Work is in place as far as it goes.", "4 windows. 1 stays on another desktop."))
        office.dawdle(0)

        // The other way round: what lies on a desktop out of sight comes back to the front, and up.
        office.spread([1: "three", 2: "two", 3: "lid", 4: "lid"])
        office.forget()
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect(office.place(1) == "one" && office.events.contains("bring safari to one") && office.events.last == "raise 1")
    }

    @Test func whatCannotBeBroughtOverStaysAndIsNamed() async throws {
        let office = Office(), (model, _, _) = model(office)
        // The browser has a second window, on a desktop of its own.
        office.stock("safari", [window(5, "safari", "Mail archive", CGRect(x: 1200, y: 100, width: 900, height: 700))])
        _ = await office.open("safari")
        _ = office.windows()
        office.spread([1: "one", 2: "two", 3: "lid", 4: "lid", 5: "three"])
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let work = try #require(model.profiles.first)
        office.spread([1: "one", 2: "one", 3: "lid", 4: "lid", 5: "one"])
        office.forget()
        model.arrange(work)
        await settle { model.arranging == nil }
        // The app with windows on two desktops stays, the other one goes.
        #expect(office.events.filter { $0.hasPrefix("bring") } == ["bring terminal to two"] && office.place(5) == "one" && office.place(2) == "two")
        #expect(model.headline == done("Work is in place as far as it goes.", "5 windows. 1 stays on another desktop: macOS moves whole apps only."))
        // An app the user tied to a desktop stays too, for another reason: none is given then.
        office.spread([1: "one", 2: "one", 3: "lid", 4: "lid", 5: "one"])
        office.tie("terminal")
        office.forget()
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect(!office.events.contains { $0.hasPrefix("bring") } && office.place(2) == "one" && model.headline.detail == "5 windows. 2 stay on another desktop.")
        // A desktop that was removed since leads nowhere either, and nothing is sent there.
        office.drop("two")
        office.forget()
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect(!office.events.contains { $0.hasPrefix("bring") })
    }

    @Test func aMinimizedWindowOutOfSightIsLeftDown() async throws {
        let office = Office(), (model, _, _) = model(office)
        office.spread([1: "one", 2: "two", 3: "lid", 4: "lid"])
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let work = try #require(model.profiles.first)
        // Brought up on a desktop that is not in front, it would take the user there.
        _ = office.setMinimized(true, 2)
        // In sight, one comes up as ever.
        _ = office.setMinimized(true, 1)
        office.forget()
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect(office.isMinimized(2) == true && office.isMinimized(1) == false && !office.events.contains("raise 2"))
        #expect(model.headline == done("Work is in place as far as it goes.", "4 windows. 1 stays minimized, on a desktop out of sight."))
        // Minimized in sight, but at home on another desktop: it comes up here and is brought over then.
        office.spread([1: "one", 2: "one", 3: "lid", 4: "lid"])
        office.forget()
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect(office.events.filter { $0.hasSuffix(" 2") || $0.hasPrefix("bring") } == ["restore 2", "move 2", "bring terminal to two"] && office.place(2) == "two")
    }

    @Test func desktopsOnlyCountWhereMacOSBringsAppsAndOnTheDeskTheyWereSavedOn() async throws {
        let office = Office(), (model, _, _) = model(office)
        // Where macOS has no way, a profile is what it was before: every window placed where it is.
        office.reachEveryDesktop()
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let plain = try #require(model.profiles.first)
        #expect(model.picture(of: plain).placements.allSatisfy { $0.desktop == nil } && !model.lacksDesktops(plain))
        #expect(model.headline.detail == "4 windows in 4 apps, for this desk.")
        // Once it has one, the old profile still works and offers to add what it lacks.
        office.spread([1: "one", 2: "two", 3: "lid", 4: "lid"])
        #expect(model.lacksDesktops(plain))
        office.forget()
        model.arrange(plain)
        await settle { model.arranging == nil }
        #expect(!office.events.contains { $0.hasPrefix("bring") } && model.headline == Headline(title: "Work is in place.", detail: "4 windows."), "nothing moved, so there is no way back")
        await keep(model, as: "Work")
        let full = try #require(model.profiles.first)
        #expect(!model.lacksDesktops(full))
        // On another desk the desktops belong to other displays: windows go by proportion, and no app is brought anywhere.
        office.unplug()
        office.spread([1: "one", 2: "one", 3: "one", 4: "one"])
        office.forget()
        model.arrange(full)
        await settle { model.arranging == nil }
        #expect(!office.events.contains { $0.hasPrefix("bring") } && model.headline.detail == "4 windows, by proportion: saved on another desk.")
    }

    @Test func closedAppsAreOpenedAndTheirWindowsPlacedAsTheyComeUp() async throws {
        let office = Office(), (model, context, _) = model(office, patience: 0.05)
        model.start()
        model.attention(true)
        // Notes has three windows when the profile is taken.
        office.quit("notes")
        office.stock("notes", [window(10, "notes", "Ideas", CGRect(x: 3440, y: 496, width: 756, height: 944)), window(11, "notes", "Minutes", CGRect(x: 4196, y: 496, width: 756, height: 472)),
                               window(12, "notes", "Todo", CGRect(x: 4196, y: 968, width: 756, height: 472))])
        _ = await office.open("notes")
        await settle { office.windows().count == 6 }
        await keep(model, as: "Work")
        let work = try #require(model.profiles.first)
        #expect(model.picture(of: work).placements.count == 6)
        let places = [10, 11, 12].map { office.frame($0) }

        // Notes and Music are closed the next morning, and Music starts without a window.
        office.quit("notes")
        office.quit("music")
        office.stock("music", [])
        office.stock("notes", [window(20, "notes", "Todo", .zero), window(21, "notes", "Ideas", .zero), window(22, "notes", "Minutes", .zero)])
        office.scatter()
        office.forget()
        model.arrange(work)
        #expect(model.headline == Headline(title: "Opening Music and Notes.", detail: "Their windows go to their places as they come up."))
        #expect(context.notes.contains("Arranges the windows of Work"))
        await settle { model.arranging == nil }
        // The windows came up one after the other and in another order: each went to the place of its name.
        #expect([21, 22, 20].map { office.frame($0) } == places)
        #expect(office.events.filter { $0.hasPrefix("open") } == ["open music", "open notes"])
        // The window Music did not bring was waited for like one on another desktop, and then let go.
        #expect(model.headline == done("Work is in place as far as it goes.", "5 of 6 windows. The others were not within reach."))
        #expect(!context.notes.contains("Arranges the windows of Work"), "nothing is left running")
    }

    @Test func anAppThatIsNotOnThisMacIsNamed() async throws {
        let office = Office(), (model, _, _) = model(office)
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let places = [1, 2, 3].map { office.frame($0) }
        office.uninstall("music")
        office.uninstall("terminal")
        office.scatter()
        office.forget()
        model.arrange(try #require(model.profiles.first))
        await settle { model.arranging == nil }
        // What can be placed is placed, nothing is waited for, and what is missing is said by name.
        #expect(office.frame(1) == places[0] && office.frame(3) == places[2] && office.events.filter { $0.hasPrefix("open") } == ["open terminal", "open music"])
        #expect(model.headline == done("Work is in place as far as it goes.", "2 of 4 windows. Terminal and Music are not on this Mac."))
        #expect(!model.isFollowing)
    }

    @Test func windowsOnAnotherDesktopFollowWhenTheUserGoesThere() async throws {
        let office = Office(), (model, context, _) = model(office)
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let places = [1, 2, 3, 4].map { office.frame($0) }
        office.scatter()
        // Two of them are on the second desktop: macOS lets no app reach them from here.
        office.hide(2, 3)
        let work = try #require(model.profiles.first)
        model.arrange(work)
        await settle { model.isFollowing }
        #expect(office.frame(1) == places[0] && office.frame(2) != places[1])
        #expect(model.headline == Headline(title: "2 of 4 windows of Work are in place.", detail: "The others are on another desktop, or closed. Go to their desktop and they follow."))
        #expect(model.states.map(\.title) == ["Work follows you across desktops"] && model.arranging == work.id)
        #expect(model.actions.map(\.label) == ["Keep the windows as they are"])
        model.pickProfile(work.id)
        #expect(model.actions.map(\.label) == ["Stop waiting for the windows of Work"])
        // The user swipes over: the two come within reach and go to their places.
        office.swipe()
        await settle { model.arranging == nil }
        #expect([1, 2, 3, 4].map { office.frame($0) } == places && model.headline == done("Work is in place.", "4 windows."))
        #expect(model.states.isEmpty && context.notes == ["Follows which windows are within reach"], "the wait is over and nothing of it is left")
    }

    @Test func theWaitForOtherDesktopsEndsByItselfOrByHand() async throws {
        let office = Office(), (model, context, _) = model(office, patience: 0.08)
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        office.hide(3)
        let work = try #require(model.profiles.first)
        model.arrange(work)
        await settle { model.isFollowing }
        // Nobody goes there: after its time the wait ends, and says how far it got.
        await settle { model.arranging == nil }
        #expect(model.headline == Headline(title: "Work is in place as far as it goes.", detail: "3 of 4 windows. The others were not within reach.") && office.watchCount == 1)
        // The chip ends it at once.
        let (patient, _, _) = self.model(office)
        patient.start()
        patient.arrange(work)
        await settle { patient.isFollowing }
        try #require(patient.states.first).end()
        #expect(patient.arranging == nil && !patient.isFollowing && patient.states.isEmpty)
        // Switching the module off in the middle of it ends it as well.
        model.arrange(work)
        await settle { model.isFollowing }
        context.revoke()
        #expect(model.arranging == nil && office.watchCount == 0 && context.isClear)
    }

    @Test func aProfileCanBeTakenBack() async throws {
        let office = Office(), (model, _, said) = model(office)
        office.spread([1: "one", 2: "two", 3: "lid", 4: "lid"])
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let work = try #require(model.profiles.first)
        #expect(!model.canTakeBack && !model.canTakeBack(work) && !model.commands(matching: "").contains { $0.title == "Put the windows back" })
        // The user has laid everything out anew since: one press on the wrong button must not cost that.
        office.spread([1: "one", 2: "one", 3: "lid", 4: "lid"])
        office.change(1, frame: CGRect(x: 1720, y: 25, width: 1720, height: 1415))
        office.change(2, frame: CGRect(x: 0, y: 25, width: 1720, height: 1415))
        _ = office.setMinimized(false, 4)
        let before = [1, 2, 3, 4].map { office.frame($0) }
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect([1, 2, 3, 4].map { office.frame($0) } != before && office.place(2) == "two" && office.isMinimized(4) == true)
        #expect(model.canTakeBack && model.canTakeBack(work) && model.commands(matching: "").contains { $0.title == "Put the windows back" })
        // Pressed a second time everything is in place already. The way back still leads to where the windows were.
        model.arrange(work)
        await settle { model.arranging == nil }
        #expect(model.headline == done("Work is in place.", "4 windows."))
        office.forget()
        model.headline.offer?.run()
        #expect(!model.canTakeBack, "one at a time")
        await settle { model.headline.title.hasPrefix("Everything") }
        #expect([1, 2, 3, 4].map { office.frame($0) } == before && office.place(2) == "one" && office.isMinimized(4) == false)
        // What was in front is in front again, and there is no way back from the way back.
        #expect(office.events.last == "raise 1" && model.headline == Headline(title: "Everything is back where it was.", detail: "4 windows, 1 of them back on its desktop."))
        #expect(!model.canTakeBack && !model.canTakeBack(work))

        // A window that was closed in between is missed, the others go back all the same. An app
        // that was only opened for the profile was nowhere before, and stays.
        office.quit("music")
        model.arrange(work)
        await settle { model.arranging == nil }
        office.quit("terminal")
        office.forget()
        model.takeBack()
        await settle { !model.canTakeBack && model.headline.title.hasPrefix("Back") || model.headline.title.hasPrefix("Everything") }
        #expect(office.frame(1) == before[0] && office.frame(3) == before[2] && !office.events.contains { $0.hasPrefix("open") })

        // With the panel closed the keys of a profile say the same in the header, way back included.
        model.arrange(work)
        await settle { model.arranging == nil }
        model.takeBack()
        await settle { !model.canTakeBack }
        model.attention(false)
        office.change(1, frame: before[0])
        model.arrange(work)
        await settle { said().last?.title.hasPrefix("Work is in place") == true }
        #expect(said().last?.offer?.title == "Undo")
        // The key that takes one window back knows what the profile did to it.
        model.takeBackFront()
        #expect(office.frame(1) == before[0])
    }

    @Test func aNewPictureCanBeTakenBack() async throws {
        let office = Office(), (model, _, _) = model(office)
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let work = try #require(model.profiles.first)
        model.setComesBack(true, work)
        // Everything lies on a heap when the user saves again by mistake.
        office.scatter()
        await keep(model, as: "Work")
        #expect(model.headline == Headline(title: "Work is kept.", detail: "4 windows in 4 apps, for this desk.", offer: .init("Undo") {}))
        #expect(model.picture(of: model.profiles[0]).placements != work.variants[model.setup.key]?.placements && model.comesBack(model.profiles[0]), "what was chosen for the profile stays")
        model.headline.offer?.run()
        #expect(model.profiles.count == 1 && model.picture(of: model.profiles[0]).placements == work.variants[model.setup.key]?.placements && model.comesBack(model.profiles[0]))
        #expect(model.headline.title == "1 profile for your windows.")
    }

    @Test func aWindowIsLeftOutOfAProfile() async throws {
        let office = Office(), (model, _, _) = model(office)
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let work = try #require(model.profiles.first)
        model.leaveOut(1, of: work)
        #expect(model.picture(of: model.profiles[0]).placements.map(\.app) == ["safari", "notes", "music"])
        #expect(model.headline == Headline(title: "Terminal is left out.", detail: "Work no longer moves that window.", offer: .init("Undo") {}))
        // The window itself stays where it is, and the profile lets go of it.
        #expect(!office.events.contains { $0.hasSuffix(" 2") })
        office.scatter()
        office.forget()
        model.arrange(model.profiles[0])
        await settle { model.arranging == nil }
        #expect(office.events.contains("move 1") && !office.events.contains("move 2"))
        // Taken back, it is in its old place.
        model.leaveOut(0, of: model.profiles[0])
        model.headline.offer?.run()
        #expect(model.picture(of: model.profiles[0]).placements.map(\.app) == ["safari", "notes", "music"])
        // Without its last window it is no profile any more, and that can be taken back as well.
        for _ in 0..<3 { model.leaveOut(0, of: try #require(model.profiles.first)) }
        #expect(model.profiles.isEmpty && model.headline.title == "Work is gone.")
        model.headline.offer?.run()
        #expect(model.picture(of: try #require(model.profiles.first)).placements.map(\.app) == ["music"])
        // Nothing can be left out of a picture that was made for another desk.
        office.dock(false)
        await settle { model.setup.title == "Lid" }
        model.leaveOut(0, of: model.profiles[0])
        #expect(model.picture(of: model.profiles[0]).placements.count == 1)
    }

    @Test func onePressKeepsTheWindowsAndThenAsksForAName() async throws {
        let office = Office(), (model, _, _) = model(office)
        model.start()
        model.attention(true)
        try #require(model.actions.first).run()
        await settle { !model.isCapturing }
        // It is kept already; the name comes after, into an empty field.
        #expect(model.profiles.map(\.name) == ["Profile 1"] && model.picked == model.profiles[0].id && model.renaming == model.profiles[0].id && model.query.isEmpty)
        #expect(model.headline == Headline(title: "What do you call it?", detail: "↩ keeps the name, Esc leaves Profile 1 as it is.") && model.prompt == "A new name for Profile 1")
        model.query = "Work"
        try #require(model.actions.first).run()
        #expect(model.profiles.map(\.name) == ["Work"] && model.renaming == nil)
        // Nobody has to think of one: the next one gets a name that is free.
        model.keepNow()
        await settle { !model.isCapturing }
        try #require(model.actions.first).run()
        model.keepNow()
        await settle { !model.isCapturing }
        #expect(model.handle(.escape) && model.profiles.map(\.name) == ["Work", "Profile 1", "Profile 2"])
    }

    @Test func aProfileComesBackWithItsDesk() async throws {
        let office = Office(), (model, context, said) = model(office)
        model.start()
        model.attention(true)
        await keep(model, as: "Desk")
        await keep(model, as: "Other")
        model.attention(false)
        let places = [1, 2, 3, 4].map { office.frame($0) }
        #expect(!office.isWatched(for: .displays) && context.notes.isEmpty, "nobody asked for it, so nothing listens")
        model.setComesBack(true, model.profiles[1])
        model.setComesBack(true, model.profiles[0])
        #expect(model.comesBack(model.profiles[0]) && !model.comesBack(model.profiles[1]), "two would undo each other")
        #expect(office.isWatched(for: .displays) && office.watchCount == 1 && context.notes == ["Waits for a desk to come back"])

        // Displays that only blink, or say something without anything being different: nothing moves.
        office.scatter()
        office.forget()
        office.dock(true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(office.events.isEmpty)
        // Away from the desk macOS throws everything onto the lid. There is no profile for that desk.
        office.dock(false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(office.events.isEmpty)
        // Back at the desk every window goes to its place, by itself and once, however often macOS says it.
        // An app that is closed by now stays closed: nobody pressed anything.
        office.quit("terminal")
        office.dock(true)
        await settle { said().last?.title.hasPrefix("Desk") == true }
        #expect([1, 3, 4].map { office.frame($0) } == [places[0], places[2], places[3]] && !office.events.contains { $0.hasPrefix("open") })
        #expect(said().last == done("Desk is in place.", "This desk is back: 3 windows.") && said().count == 1 && !model.isFollowing)
        #expect(office.events.filter { $0.hasPrefix("move") }.count == 3)

        // Docked with the lid shut and the screen locked: macOS hands out no window then. It waits
        // for somebody to be there, and listens for that only as long.
        office.dock(false)
        try await Task.sleep(for: .milliseconds(100))
        office.scatter()
        office.leave()
        office.forget()
        office.dock(true)
        await settle { office.isWatched(for: .arrival) }
        #expect(office.events.isEmpty && context.notes.contains("Waits until the screen is unlocked"))
        office.arrive()
        await settle { said().count == 2 }
        #expect(office.frame(1) == places[0] && !office.isWatched(for: .arrival))

        // Another start of the app remembers it, and starts out from the desk it finds.
        let (later, _, _) = self.model(office)
        later.start()
        #expect(later.comesBack(later.profiles[0]) == false && office.watchCount == 2, "the desk is only known once somebody looks")
        later.attention(true)
        #expect(later.comesBack(later.profiles[0]))
        later.attention(false)
        // Switched off, for the profile or as a module, nothing listens any more.
        later.setComesBack(false, later.profiles[0])
        #expect(office.watchCount == 1)
        context.revoke()
        #expect(office.watchCount == 0 && context.isClear)
    }

    @Test func aDeskThatComesBackDoesNotGetInTheWay() async throws {
        let office = Office(), (model, _, said) = model(office)
        model.start()
        model.attention(true)
        await keep(model, as: "Desk")
        model.setComesBack(true, model.profiles[0])
        model.attention(false)
        // Nothing of it is open: there is nothing to move, and nothing to say.
        office.dock(false)
        try await Task.sleep(for: .milliseconds(100))
        for app in ["safari", "terminal", "notes", "music"] { office.quit(app) }
        office.forget()
        office.dock(true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(office.events.isEmpty && said().isEmpty)
        // Without the permission it keeps quiet as well: a question nobody expects helps nobody.
        office.dock(false)
        try await Task.sleep(for: .milliseconds(100))
        office.shut()
        office.dock(true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(office.asked == 0 && said().isEmpty)
    }

    @Test func aProfileIsShownDesktopByDesktop() async throws {
        let office = Office(), (model, _, _) = model(office)
        office.spread([1: "one", 2: "two", 3: "lid", 4: "lid"])
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let sheets = model.sheets(of: try #require(model.profiles.first))
        #expect(sheets.map(\.desk.name) == ["Wide", "Wide", "Lid"] && sheets.map(\.desktop) == ["one", "two", "lid"])
        #expect(sheets.map { $0.windows.map(\.placement.app) } == [["safari"], ["terminal"], ["notes", "music"]] && sheets[1].windows.map(\.index) == [3])
        #expect(model.path(of: "safari") == "/Applications/Safari.app")
        // On another desk the desktops say nothing: one picture for each display that is there.
        office.dock(false)
        await settle { model.setup.title == "Lid" }
        #expect(model.sheets(of: model.profiles[0]).map { $0.windows.count } == [4] && model.sheets(of: model.profiles[0])[0].desktop == nil)
    }

    @Test func thePlaceUnderThePointerIsShownBeforeAnythingMoves() async throws {
        let office = Office(), (model, _, _) = model(office)
        model.start()
        model.attention(true)
        await settle { model.windows.count == 4 }
        #expect(model.destination(of: .tile(.rightHalf)) == CGRect(x: 1720, y: 25, width: 1720, height: 1415) && model.keys(of: .tile(.rightHalf)) == "⌃⌥→")
        #expect(model.destination(of: .display(1))?.minX == 3440 && model.keys(of: .display(1)) == "⌃⌥⌘→" && model.keys(of: .display(-1)) == "⌃⌥⌘←")
        #expect(office.events.isEmpty)
        // It is where the window then goes, the second press included.
        for _ in 0..<2 {
            let shown = model.destination(of: .tile(.rightHalf))
            model.send(to: .tile(.rightHalf))
            #expect(office.frame(1) == shown)
        }
        // With one display there is no next one to go to.
        office.dock(false)
        await settle { model.setup.title == "Lid" }
        #expect(model.destination(of: .display(1)) == nil)
        model.pointed = .tile(.center)
        model.attention(false)
        #expect(model.pointed == nil)
    }

    @Test func aProfileGetsKeysInItsRow() async throws {
        let office = Office(), (model, context, _) = model(office)
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        let work = try #require(model.profiles.first)
        #expect(model.keys(of: work) == nil && !model.isWaitingForKeys(of: work))
        model.askForKeys(of: work)
        #expect(model.isWaitingForKeys(of: work) && model.headline == Headline(title: "Press the keys for Work.", detail: "With ⌘, ⌥ or ⌃ among them. Esc leaves it as it is."))
        #expect(context.host.shortcuts.take(.controlOption(13, "W")) == nil && model.keys(of: work) == "⌃⌥W" && !model.isWaitingForKeys(of: work))
        // A second press on the line gives up on it.
        model.askForKeys(of: work)
        model.askForKeys(of: work)
        #expect(!model.isWaitingForKeys(of: work) && model.keys(of: work) == "⌃⌥W")
    }

    @Test func aWindowGoesToAPlaceOnItsDisplay() async throws {
        let office = Office(), (model, _, said) = model(office)
        model.start()
        model.attention(true)
        await settle { model.windows.count == 4 }
        model.scope = "places"
        #expect(model.headline == Headline(title: "Safari is in front.", detail: "Release notes · Wide") && !model.isSearchable && model.actions.isEmpty)
        // Without a pick the window in front goes; the same place again leads on to two thirds.
        model.send(to: .tile(.rightHalf))
        #expect(office.frame(1) == CGRect(x: 1720, y: 25, width: 1720, height: 1415) && model.windows[0].frame.minX == 1720)
        model.send(to: .tile(.rightHalf))
        #expect(office.frame(1) == CGRect(x: 1147, y: 25, width: 2293, height: 1415))
        // A window picked on the map goes instead, on the display it is on.
        model.pick(3)
        #expect(model.headline == Headline(title: "Notes", detail: "Ideas · Lid") && model.target?.ticket == 3)
        model.send(to: .tile(.topLeft))
        #expect(office.frame(3) == CGRect(x: 3440, y: 496, width: 756, height: 472))
        // To the next display it takes the same share with it, and comes back the same way.
        model.send(to: .display(1))
        #expect(office.frame(3) == CGRect(x: 0, y: 25, width: 1720, height: 708))
        model.send(to: .display(1))
        #expect(office.frame(3) == CGRect(x: 3440, y: 496, width: 756, height: 472))
        model.pick(3)
        #expect(model.selected == nil)

        // The arrow keys walk through the windows, Esc lets go.
        #expect(model.handle(.down(extending: false)) && model.selected == 1 && model.handle(.down(extending: false)) && model.selected == 2)
        #expect(model.handle(.up(extending: false)) && model.selected == 1 && model.handle(.escape) && model.selected == nil && !model.handle(.escape))

        // A shortcut pressed anywhere moves the window the user is in, with nobody looking.
        model.attention(false)
        model.sendFront(to: .tile(.maximize))
        #expect(office.frame(1) == wide.visible)
        model.sendFront(to: .display(-1))
        #expect(office.frame(1) == lid.visible)
        // One key takes a window back to where it was before it was sent to places, however many in a row.
        let start = try #require(office.frame(2))
        office.hide(1)
        model.sendFront(to: .tile(.leftHalf))
        model.sendFront(to: .tile(.leftHalf))
        model.sendFront(to: .tile(.topRight))
        #expect(office.frame(2) == CGRect(x: 1720, y: 25, width: 1720, height: 708))
        model.takeBackFront()
        #expect(office.frame(2) == start)
        // Nothing more to take back, and that is said instead of moving anything.
        office.forget()
        model.takeBackFront()
        #expect(office.events.isEmpty && said().last == Headline(title: "Terminal is where you put it.", detail: "There is no place to take it back from."))
        // A window moved by hand in between starts anew from where it is then.
        model.sendFront(to: .tile(.leftHalf))
        _ = office.move(2, to: CGRect(x: 300, y: 200, width: 900, height: 600))
        office.forget()
        model.sendFront(to: .tile(.maximize))
        model.takeBackFront()
        #expect(office.frame(2) == CGRect(x: 300, y: 200, width: 900, height: 600))
        office.bring(1)

        // A window that does not take the move: said, not passed over.
        office.fix(1)
        model.sendFront(to: .tile(.leftHalf))
        #expect(said().last == Headline(title: "Safari keeps its window where it is.", detail: "It did not take the move.", isAlert: true))
        // With a single display there is no next one, and nothing moves.
        office.unplug()
        office.forget()
        model.sendFront(to: .display(1))
        #expect(office.events.isEmpty)
    }

    @Test func withoutTheUsersYesNothingIsMoved() async throws {
        let office = Office(), (model, _, said) = model(office)
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        office.shut()
        office.forget()
        model.attention(true)
        #expect(!model.isAllowed && model.windows.isEmpty)
        #expect(model.headline == Headline(title: "macOS keeps the windows to itself.", detail: "Moving them needs the Accessibility permission.", isAlert: true, offer: .init("Allow") {}))
        model.headline.offer?.run()
        #expect(office.asked == 1)
        model.arrange(try #require(model.profiles.first))
        await keep(model, as: "Other")
        #expect(model.arranging == nil && model.profiles.count == 1 && office.events.isEmpty && office.asked == 3)
        model.attention(false)
        model.sendFront(to: .tile(.leftHalf))
        #expect(office.events.isEmpty && said().last == Headline(title: "macOS keeps the windows to itself.", detail: "Allow Forcequitter under Privacy & Security › Accessibility.", isAlert: true))
    }

    @Test func aProfileIsRenamedExtendedAndRemovedWithAWayBack() async throws {
        let office = Office(), (model, context, _) = model(office)
        model.start()
        model.attention(true)
        await keep(model, as: "Work")
        office.quit("music")
        await keep(model, as: "Call")
        #expect(model.headline.title == "Call is kept." && model.profiles.map(\.name) == ["Work", "Call"])

        // The arrow keys pick a row; a picked profile takes the headline, and Return puts it in place.
        #expect(model.handle(.down(extending: false)) && model.picked == model.profiles[0].id && model.handle(.down(extending: false)) && model.picked == model.profiles[1].id)
        model.attention(false)
        model.attention(true)
        #expect(model.headline == Headline(title: "Call", detail: "3 windows in 3 apps, saved for this desk."))
        #expect(model.actions.map(\.label) == ["Put Call in place"])

        // A new name is typed into the text field.
        model.startRenaming(model.profiles[1])
        #expect(model.query == "Call" && model.prompt == "A new name for Call" && model.headline.title == "What do you call it?")
        model.query = "work"
        try #require(model.actions.first).run()
        #expect(model.headline == Headline(title: "There is a work already.", detail: "Two profiles of one name could not be told apart.", isAlert: true) && model.renaming != nil)
        model.query = "Meeting"
        try #require(model.actions.first).run()
        #expect(model.profiles.map(\.name) == ["Work", "Meeting"] && model.renaming == nil && model.query.isEmpty)
        #expect(context.host.shortcuts.entries.suffix(2).map(\.title) == ["Arrange: Work", "Arrange: Meeting"])
        // Esc first leaves the name, then the row.
        model.startRenaming(model.profiles[1])
        #expect(model.handle(.escape) && model.renaming == nil && model.picked != nil && model.handle(.escape) && model.picked == nil && !model.handle(.escape))

        // The windows of a second desktop join what the profile holds; one that is in it already takes its new place.
        office.hide(1, 2, 3)
        office.swipe()
        office.stock("mail", [window(30, "mail", "Inbox", CGRect(x: 0, y: 25, width: 1720, height: 1415))])
        _ = await office.open("mail")
        _ = office.windows()
        office.hide(1, 2, 3)
        model.add(to: model.profiles[1])
        await settle { !model.isCapturing }
        #expect(model.picture(of: model.profiles[1]).placements.map(\.app) == ["safari", "terminal", "notes", "mail"])
        #expect(model.headline == done("Meeting holds this desktop too.", "4 windows in 4 apps in all."))

        // Removed, with a way back for a moment.
        let meeting = model.profiles[1]
        model.remove(meeting)
        #expect(model.profiles.map(\.name) == ["Work"] && model.headline.title == "Meeting is gone." && model.headline.offer?.title == "Undo")
        #expect(context.host.shortcuts.entries.last?.title == "Arrange: Work")
        model.headline.offer?.run()
        #expect(model.profiles.map(\.name) == ["Work", "Meeting"] && model.profiles[1] == meeting)

        // The palette puts a profile in place, and offers the places once somebody types.
        #expect(model.commands(matching: "").map(\.title) == ["Arrange: Work", "Arrange: Meeting"])
        #expect(model.commands(matching: "left").count == 2 + 15 + 2)
        office.scatter()
        try #require(model.commands(matching: "left").first { $0.title == "Window: left half" }).run()
        #expect(office.frame(30) == CGRect(x: 0, y: 25, width: 1720, height: 1415))
    }
}
