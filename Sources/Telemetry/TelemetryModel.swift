import ForcequitterKit
import Foundation
import ModuleKit
import Observation
import TelemetryCore

/// State and behaviour behind the readings and the list of ports.
@MainActor
@Observable
public final class TelemetryModel {
    /// Where the readings come from. Replaced in previews and tests.
    struct World: Sendable {
        var snapshot: @Sendable (Telemetry.Wanted) async -> Snapshot
        var ports: @Sendable () -> [ListeningPort] = { Ports.listening() }
        var end: @Sendable (pid_t) -> Bool = { Ports.end($0) }

        static func real() -> World {
            let telemetry = Telemetry()
            return World(snapshot: { await telemetry.snapshot($0) })
        }
    }

    /// A reading that can be shown in the menu bar.
    enum Reading: String, CaseIterable, Codable, Sendable {
        case processor, memory, heat, network

        var title: String { ["Processor", "Memory", "Heat", "Network"][Self.allCases.firstIndex(of: self)!] }
    }

    enum Area: String, CaseIterable {
        case overview, ports

        var title: String { self == .overview ? "Overview" : "Ports" }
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
    /// False until the machine has been looked at twice, which is what loads and rates need.
    private(set) var hasReadings = false
    private(set) var ports: [ListeningPort] = []
    private(set) var shown: Set<Reading> = []
    private(set) var notice: Headline?
    var area = Area.overview {
        didSet { if area != oldValue, area == .ports { lookAtPorts() } }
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
        // The menu bar alone is looked after at a slower pace than the readings on screen.
        if !shown.isEmpty { wind() }
        if isOnScreen {
            look()
        } else {
            noticeEnd?.release()
            notice = nil
            query = ""
        }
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
        // On screen everything is shown, so everything is read. For the menu bar alone a look
        // brings what is shown there and leaves the dozens of other sensors alone.
        let wanted: Telemetry.Wanted = isOnScreen ? .everything : shown.contains(.heat) ? .heat : []
        Task { [weak self, world] in
            let snapshot = await world.snapshot(wanted)
            self?.take(snapshot)
        }
        if isOnScreen, area == .ports { lookAtPorts() }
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
        if isOnScreen || now.graphics != nil { graphics.add(now.graphics ?? 0) }
        traffic.add(now.received)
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

    var visiblePorts: [ListeningPort] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return ports.filter { needle.isEmpty || String($0.port).contains(needle) || $0.name.localizedCaseInsensitiveContains(needle) }
    }

    private func lookAtPorts() {
        Task { [weak self, world] in
            let listening = await Task.detached { world.ports() }.value
            if listening != self?.ports { self?.ports = listening }
        }
    }

    /// Ends the process that listens on a port.
    func end(_ port: ListeningPort) {
        Task { [world] in
            let isGone = await Task.detached { world.end(port.pid) }.value
            ports = await Task.detached { world.ports() }.value
            show(isGone ? Headline(title: "Port \(port.port) is free.", detail: "\(port.name) was ended.")
                : Headline(title: "\(port.name) holds on to port \(port.port).", detail: "It belongs to another user or is gone already.", isAlert: true))
        }
    }

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeEnd?.release()
        noticeEnd = context.after(notice.isAlert ? 8 : 5) { [weak self] in self?.notice = nil }
    }
}

/// How the readings are written.
enum Format {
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
