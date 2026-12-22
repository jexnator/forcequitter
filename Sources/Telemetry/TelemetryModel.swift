import AppKit
import ForcequitterKit
import ModuleKit
import Observation
import ProcessesCore
import TelemetryCore

/// State and behaviour behind the readings and the list of ports.
@MainActor
@Observable
public final class TelemetryModel {
    /// Where the readings come from. Replaced in previews and tests.
    struct World: Sendable {
        var snapshot: @Sendable (Telemetry.Wanted) async -> Snapshot
        /// Who takes most. Told whether the root helper may be asked for what belongs to others.
        var takers: @Sendable (Bool) async -> Takers
        var ports: @Sendable () -> [ListeningPort] = { Ports.listening() }
        var end: @Sendable (ListeningPort) -> Bool = { Ports.end($0) }
        /// Opens a page of System Settings.
        var openSettings: @MainActor @Sendable (String) -> Void = { page in
            if let url = URL(string: "x-apple.systempreferences:\(page)") { NSWorkspace.shared.open(url) }
        }

        static func real() -> World {
            let telemetry = Telemetry(), meter = TakerMeter()
            return World(snapshot: { await telemetry.snapshot($0) }, takers: { isRooted in
                await meter.takers { user in
                    (isRooted ? try? RootAccess.send(UsageCall(reader: user)).get() : nil) ?? Usage.overheard(by: user)
                }
            })
        }
    }

    /// A reading that can be shown in the menu bar.
    enum Reading: String, CaseIterable, Codable, Sendable {
        case processor, memory, heat, network

        var title: String { ["Processor", "Memory", "Heat", "Network"][Self.allCases.firstIndex(of: self)!] }
    }

    enum Area: String, CaseIterable {
        case overview, ports, bar

        var title: String { ["Overview", "Ports", "Menu bar"][Self.allCases.firstIndex(of: self)!] }
    }

    struct Settings: Codable, Equatable, Sendable {
        var shown: [Reading] = []
    }

    private(set) var now = Snapshot()
    /// What the menu bar shows: the look that was last worth drawing there, and the traffic up to it.
    private(set) var bar = Snapshot()
    private(set) var barTraffic: [Double] = []
    private(set) var load = History()
    private(set) var graphics = History()
    private(set) var traffic = History()
    private(set) var upload = History()
    /// Who is behind the readings on screen.
    private(set) var takers = Takers()
    /// False until the machine has been looked at twice, which is what loads and rates need.
    private(set) var hasReadings = false
    /// Nil until somebody wanted to know them.
    private(set) var ports: [ListeningPort]?
    private(set) var shown: Set<Reading> = []
    private(set) var notice: Headline?
    var area = Area.overview {
        didSet { if area != oldValue, isOnScreen { resume() } }
    }
    public var query = ""

    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let world: World
    @ObservationIgnored private let store: Store<Settings>
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored let userName: String?
    @ObservationIgnored private var clock: Hold?
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private var calm = Calm()
    @ObservationIgnored private var isOnScreen = false
    @ObservationIgnored private var looks = 0
    /// How many looks the menu bar has not followed, and whether it shows one at all.
    @ObservationIgnored private var held = 0
    @ObservationIgnored private var hasBar = false
    /// The palette has asked for a port since it was opened.
    @ObservationIgnored private var isSought = false

    /// Seconds between two looks: while the readings are on screen, and for the menu bar alone.
    static let pace: (onScreen: TimeInterval, menuBar: TimeInterval) = (2, 4)
    /// The menu bar follows after this many looks at the latest, however little moved.
    static let patience = 3

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: .real(), isLive: true)
    }

    init(context: ModuleContext, world: World, isLive: Bool, userName: String? = nil, shown: Set<Reading> = []) {
        self.context = context
        self.world = world
        self.isLive = isLive
        self.userName = userName ?? NSFullUserName().split(separator: " ").first.map(String.init)
        store = Store(file: context.directory.appending(path: "telemetry.json"))
        self.shown = isLive ? Set(store.load()?.shown ?? []) : shown
    }

    // MARK: Lifecycle

    public func start() {
        wind()
    }

    public func attention(_ isOnScreen: Bool) {
        self.isOnScreen = isOnScreen
        if isOnScreen {
            // The menu bar alone is looked after at a slower pace than the readings on screen.
            if !shown.isEmpty { wind() }
            resume()
        } else {
            if !shown.isEmpty { wind() }
            noticeEnd?.release()
            (notice, query, ports, takers) = (nil, "", nil, Takers())
        }
    }

    /// A page comes on screen, and is not left waiting for the next beat of the clock.
    private func resume() {
        // What was seen on a visit long ago is no beginning for a line that goes on now.
        if now.at > 0, ProcessInfo.processInfo.systemUptime - now.at > Telemetry.memory {
            (now, calm, looks, hasReadings) = (Snapshot(), Calm(), 0, false)
            (load, graphics, traffic, upload) = (History(), History(), History(), History())
        }
        look()
        // A load takes two looks. The second one comes at once, the clock takes over from there.
        context.after(0.7) { [weak self] in if self?.isOnScreen == true { self?.look() } }
    }

    /// Sets the one clock of the module: it ticks while the readings are on screen, and beyond
    /// that only if the user put one of them into the menu bar.
    private func wind() {
        clock?.release()
        let always = !shown.isEmpty, seconds = isOnScreen || !always ? Self.pace.onScreen : Self.pace.menuBar
        clock = context.sample(every: seconds, "Reads the machine every \(Int(seconds)) s" + (always ? " for the menu bar" : ""), always: always) { [weak self] in
            self?.look()
        }
    }

    private func look() {
        // The overview shows everything, so everything is read. For the menu bar alone a look
        // brings what is shown there and leaves the dozens of other sensors alone.
        let isOverview = isOnScreen && area == .overview
        if isOverview || !shown.isEmpty {
            let wanted: Telemetry.Wanted = isOverview ? .everything : shown.contains(.heat) ? .heat : []
            Task { [weak self, world] in
                let snapshot = await world.snapshot(wanted)
                self?.take(snapshot)
            }
        }
        if isOnScreen, area == .ports { lookAtPorts() }
        guard isOverview else { return }
        let isRooted = context.host.root == .on
        Task { [weak self, world] in
            let takers = await world.takers(isRooted)
            if self?.isOnScreen == true { self?.take(takers) }
        }
    }

    func take(_ takers: Takers) {
        if takers != self.takers { self.takers = takers }
    }

    func take(_ snapshot: Snapshot) {
        looks += 1
        // The first look has nothing to measure a load or a rate against: it is kept out of
        // what is shown, and out of what the next looks are calmed against.
        guard looks > 1 else { return now = snapshot }
        now = calm.take(snapshot)
        hasReadings = true
        load.add(now.load)
        // A look for the menu bar alone does not ask the graphics processor: the line has no gap for it.
        if let load = now.graphics { graphics.add(load) }
        traffic.add(now.received)
        upload.add(now.sent)
        // The menu bar follows what is on screen look by look. On its own it follows what
        // moved, and what merely trembled only after a while.
        held += 1
        guard isOnScreen || !hasBar || held >= Self.patience || now.isNews(after: bar) else { return }
        (bar, barTraffic, held, hasBar) = (now, Array(traffic.scaled().suffix(16)), 0, true)
    }

    // MARK: Menu bar

    func setShown(_ reading: Reading, _ isOn: Bool) {
        let wasEmpty = shown.isEmpty
        if isOn { shown.insert(reading) } else { shown.remove(reading) }
        if isLive { try? store.save(Settings(shown: Reading.allCases.filter(shown.contains))) }
        if shown.isEmpty != wasEmpty { wind() }
    }

    // MARK: Ports

    /// The ports in the two groups that matter: what the network can reach, and what it cannot.
    var portGroups: [(title: String, ports: [ListeningPort])] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let found = (ports ?? []).filter { port in
            needle.isEmpty || [String(port.port), port.name, port.service?.rawValue, port.folder].contains { $0?.localizedCaseInsensitiveContains(needle) == true }
        }
        return [("Open to the network", found.filter { !$0.isLocal }), ("This Mac only", found.filter(\.isLocal))].filter { !$0.1.isEmpty }
    }

    /// The palette asks for a port: who holds it is looked up right then, once, and let go of
    /// when the palette closes.
    public func seek(_ query: String?) {
        guard let query else {
            isSought = false
            if !(isOnScreen && area == .ports) { ports = nil }
            return
        }
        guard !isSought, Self.port(in: query) != nil else { return }
        isSought = true
        lookAtPorts()
    }

    /// Another module or a link leads here: to the ports, the menu bar or the overview.
    public func visit(_ place: String) {
        if let area = Area(rawValue: place) { self.area = area }
    }

    private func lookAtPorts() {
        Task { [weak self, world] in
            let listening = await Task.detached { world.ports() }.value
            if listening != self?.ports { self?.ports = listening }
        }
    }

    /// Ends the process that listens on a port.
    func end(_ port: ListeningPort) {
        Task { [weak self, world] in
            let isGone = await Task.detached { world.end(port) }.value
            let left = await Task.detached { world.ports() }.value
            guard let self else { return }
            ports = left
            guard isGone else {
                return show(Headline(title: "\(port.name) holds on to port \(port.port).", detail: "It belongs to another user or is gone already.", isAlert: true))
            }
            show(Headline(title: "Port \(port.port) is free.", detail: "\(port.name) was ended."))
            // A service that macOS keeps alive is back within moments, and then the port is not free at all.
            context.after(1.5) { [weak self] in self?.lookAgain(for: port) }
        }
    }

    private func lookAgain(for port: ListeningPort) {
        Task { [weak self, world] in
            let left = await Task.detached { world.ports() }.value
            guard let self, isOnScreen else { return }
            ports = left
            guard let back = left.first(where: { $0.port == port.port && $0.path == port.path }) else { return }
            show(Headline(title: "Port \(port.port) is taken again.", detail: "macOS keeps \(back.name) alive. Force quit keeps it out.", isAlert: true,
                          offer: way("name", back.path).map { Headline.Offer("Show it", run: $0) }))
        }
    }

    /// Where the switch of a service of macOS is.
    func openSettings(_ service: SystemService) {
        world.openSettings(service.page)
    }

    var fansWay: (@MainActor () -> Void)? { now.fans.isEmpty ? nil : context.host.way(to: "fans") }

    /// The way to a program in the list of all programs, sorted by what it is about.
    func way(_ order: String, _ path: String?) -> (@MainActor () -> Void)? {
        context.host.way(to: "processes", order + (path.map { "/" + Location.root(of: $0).dropFirst() } ?? ""))
    }

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeEnd?.release()
        noticeEnd = context.after(notice.isAlert ? 8 : 5) { [weak self] in self?.notice = nil }
    }
}

extension ListeningPort {
    /// What tells it apart from others of its name: the folder it works in, the app it belongs to, or its number.
    var place: String {
        if service != nil { return "\(name), part of macOS" }
        if let folder { return "in \((folder as NSString).abbreviatingWithTildeInPath) · pid \(pid)" }
        let app = Location.name(of: Location.root(of: path))
        return (app == name ? "" : app + " · ") + "pid \(pid)" + (isOwn ? "" : " · another user's")
    }

    /// The bundle whose icon tells most, or the executable itself.
    var icon: String { Location.root(of: path) }
}

extension SystemService {
    /// What stands for it in System Settings, or comes closest to that.
    var symbol: String {
        switch self {
        case .remoteLogin: "terminal"
        case .fileSharing: "folder"
        case .screenSharing: "rectangle.on.rectangle"
        case .remoteManagement: "desktopcomputer"
        case .scripting: "applescript"
        case .printerSharing: "printer"
        case .airPlay: "airplayvideo"
        case .handoff: "macbook.and.iphone"
        }
    }
}

/// How the readings are written.
enum Format {
    /// "0.6", "3.4", "12": one digit after the point while it says something.
    static func cores(_ count: Double) -> String {
        count < 9.95 ? String(format: "%.1f", count) : String(Int(count.rounded()))
    }

    /// A share between 0 and 1 as whole percent.
    static func percent(_ share: Double) -> String {
        "\(Int((share * 100).rounded())) %"
    }

    /// Bytes per second in the unit that keeps the number short: "84 KB/s", "1.2 MB/s".
    static func rate(_ bytes: Double) -> String {
        size(bytes) + "/s"
    }

    static func size(_ bytes: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = max(bytes, 0), unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return (unit > 1 && value < 100 ? String(format: "%.1f", value) : String(Int(value.rounded()))) + " " + units[unit]
    }

    /// A rate in at most four characters for the menu bar: "0K", "84K", "1.2M", "12M", "1.5G".
    /// Anything below a kilobyte is nothing worth a digit.
    static func brief(_ bytes: Double) -> String {
        var value = max(bytes, 0) / 1024
        for unit in ["K", "M", "G"] {
            if value < 1000 || unit == "G" {
                return (unit != "K" && value < 10 ? String(format: "%.1f", value) : String(Int(value.rounded()))) + unit
            }
            value /= 1024
        }
        return "0K"
    }

    static func degrees(_ value: Double) -> String {
        "\(Int(value.rounded()))°"
    }

    /// Fills up on the left with spaces that are as wide as a digit.
    static func padded(_ text: String, to width: Int) -> String {
        String(repeating: "\u{2007}", count: max(width - text.count, 0)) + text
    }
}
