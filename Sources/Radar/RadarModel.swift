import AppKit
import ForcequitterKit
import ModuleKit
import Observation
import RadarCore
import TelemetryCore

/// State and behaviour behind Radar: who else is on this network.
@MainActor
@Observable
public final class RadarModel {
    /// What the module shows.
    enum Area: String, CaseIterable {
        /// The devices on this network.
        case devices
        /// How fast the connection to the internet is.
        case speed

        var title: String { self == .devices ? "Devices" : "Speed" }
    }

    /// How the devices are shown; kept between launches.
    struct Settings: Codable, Equatable, Sendable {
        /// Addresses, makers and answer times with every device.
        var showsDetails = false
    }

    /// A few questions in a row to one device, to see how steadily it answers.
    struct Pinging: Equatable, Sendable {
        var device: Device.ID
        /// The answers so far, in seconds; nil for a question that stayed unanswered.
        var answers: [TimeInterval?] = []
        var isRunning = true
    }

    /// Where a measurement of the connection stands.
    enum Phase: Equatable {
        case idle
        /// Running, with what is going through the line right now in bits per second.
        case measuring(down: Double, up: Double)
        case failed
    }

    /// What is seen of a measurement while it runs: what went through the line a few times a
    /// second, and how the router answered meanwhile.
    struct Live: Equatable, Sendable {
        var down: [Double] = []
        var up: [Double] = []
        /// Answers of the router in milliseconds while the line was idle and while it was busy.
        var routerIdle: [Double] = []
        var routerBusy: [Double] = []
        var asked = 0
        var lost = 0
        var link: LinkFacts?
        var gateway: String?

        /// Which way the line is being measured right now. Nil before anything moves.
        var isSending: Bool? {
            guard let down = down.last, let up = up.last, max(down, up) > 1_000_000 else { return nil }
            return up > down
        }
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        var scan: @Sendable () async -> Look = {
            await background {
                var world = Radar.World()
                world.helper = { (try? RootAccess.send(RadarCall.look).get()).map { Neighborhood(neighbors: $0.neighbors, quiet: Set($0.quiet)) } }
                return Radar.scan(world)
            }
        }
        var now: @Sendable () -> Date = { Date() }
        var copy: @MainActor @Sendable (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        var openSettings: @MainActor @Sendable () -> Void = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") { NSWorkspace.shared.open(url) }
        }
        /// Starts a measurement of the connection. Returns how to wait for it and how to call it off.
        var measure: @Sendable () -> (result: @Sendable () async -> SpeedResult?, cancel: @Sendable () -> Void) = {
            let run = SpeedTest.Run()
            return ({ await run.result() }, { run.cancel() })
        }
        /// Bytes since boot through the real network interfaces.
        var traffic: @Sendable () -> (received: UInt64, sent: UInt64) = { NetworkMeter.totals() }
        var canMeasure = SpeedTest.isAvailable
        /// How this Mac is attached: the interface the internet is reached through, what its link
        /// says about itself, and the router's address.
        var path: @Sendable () async -> (link: LinkFacts?, gateway: String?) = {
            await background {
                let link = Link.current()
                return (link.flatMap { Wireless.facts(for: $0.interface) }, link?.gateway)
            }
        }
        /// How long one address takes to answer, in seconds. Nil if it kept silent.
        var echo: @Sendable (String) async -> TimeInterval? = { address in await background { Echo.times(to: [address], rounds: 1, waiting: 0.6)[address] } }
        /// Asks one device a few times how long it takes to answer and hands over each answer as it comes.
        var ping: @Sendable (String, @escaping @Sendable (TimeInterval?) -> Void) async -> Void = { address, report in
            await background { Echo.series(to: address, report: report) }
        }
        /// What a device offers, from a closer look at it.
        var services: @Sendable (String) async -> [Service] = { address in await background { Services.offered(by: address) } }
        var open: @MainActor @Sendable (URL) -> Void = { NSWorkspace.shared.open($0) }
        /// The helper's tables of neighbours, by both kinds of address. Nil without root access.
        var tables: @Sendable () async -> RadarReply? = { await HelperLine.ask(RadarCall.neighbors) }
        /// Opens the line the fence is held over.
        var connect: @Sendable (_ onLoss: @escaping @Sendable () -> Void) -> HelperLine<RadarCall>? = { HelperLine.open(onLoss: $0) }
    }

    /// What the last look came back with; nil before the first one.
    private(set) var look: Look?
    /// The devices that were on this network before and are not here now.
    private(set) var away: [Device] = []
    private(set) var isLooking = false
    var area = Area.devices
    var search = ""
    /// The device that is picked on the scope or in the list.
    private(set) var selected: Device.ID?
    private(set) var settings = Settings()
    private(set) var pinging: Pinging?
    /// What a closer look found, by device. Kept until the next look at the network.
    private(set) var services: [Device.ID: [Service]] = [:]
    private(set) var lookingCloser: Set<Device.ID> = []
    /// The device whose name is being typed into the text field at the bottom, and what is typed so far.
    private(set) var renaming: Device.ID?
    var draft = ""
    /// Whether the fence around the shut-out devices stands right now.
    private(set) var isFenced = false
    private(set) var phase = Phase.idle
    private(set) var live = Live()
    /// The last measurement, and the ones before it.
    private(set) var speed: SpeedResult?
    private(set) var history = SpeedHistory()
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored private let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<Acquaintances>
    @ObservationIgnored private var known = Acquaintances()
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var lookedAt = Date.distantPast
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private let speeds: Store<SpeedHistory>
    @ObservationIgnored private var cancelMeasuring: (@Sendable () -> Void)?
    @ObservationIgnored private var follow: Hold?
    @ObservationIgnored private var counted: (received: UInt64, sent: UInt64, at: TimeInterval)?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private let preferences: Store<Settings>
    @ObservationIgnored private var line: HelperLine<RadarCall>?
    @ObservationIgnored private var watch: Hold?
    /// What the fence stands around right now, so that it is only rebuilt when that changes.
    @ObservationIgnored private var fenced: Set<Barred> = []
    /// How often the addresses of shut-out devices are looked up again while the fence stands.
    private static let vigilance: TimeInterval = 30
    /// How often Radar looks while somebody watches: who comes and who goes shows by itself.
    private static let rhythm: TimeInterval = 30

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World(), isLive: true)
    }

    /// - Parameters:
    ///   - past: Looks that count as taken before, for previews and tests.
    ///   - speeds: Measurements that count as taken before, likewise.
    init(context: ModuleContext, world: World, isLive: Bool, past: [(devices: [Device], at: Date)] = [], speeds earlier: [SpeedResult] = []) {
        self.context = context
        self.world = world
        self.isLive = isLive
        store = Store(file: context.directory.appending(path: "radar.json"))
        speeds = Store(file: context.directory.appending(path: "speed.json"))
        preferences = Store(file: context.directory.appending(path: "radar-view.json"))
        if isLive {
            settings = preferences.load() ?? Settings()
            known = store.load() ?? Acquaintances()
            history = speeds.load() ?? SpeedHistory()
            speed = history.results.last
        }
        past.forEach { _ = known.meet($0.devices, at: $0.at) }
        earlier.forEach { history.add($0) }
        if !earlier.isEmpty { speed = earlier.last }
    }

    // MARK: Lifecycle

    /// Devices that were shut out stay shut out: the fence goes up again as soon as the module
    /// runs, without looking at the network. The network itself is only ever asked while the
    /// user is here to see it: this clock stands still while the module is out of sight.
    public func start() {
        context.sample(every: Self.rhythm, "Looks at the network while Radar is on screen") { [weak self] in self?.glance() }
        if hasBarred { Task { [weak self] in await self?.fence() } }
    }

    /// Looks when the module comes on screen, unless it has looked a moment ago.
    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            noticeEnd?.release()
            return notice = nil
        }
        if world.now().timeIntervalSince(lookedAt) >= Self.rhythm { glance() }
    }

    /// Looks again by itself, and never into the middle of something the user is doing.
    private func glance() {
        guard area == .devices, renaming == nil, pinging?.isRunning != true, lookingCloser.isEmpty else { return }
        scan()
    }

    public func stop() {
        cancelMeasuring?()
        // Switched off, the module holds nothing: the fence comes down with the line.
        line?.close()
        line = nil
        isFenced = false
    }

    // MARK: Speed

    var isMeasuring: Bool {
        if case .measuring = phase { true } else { false }
    }

    var canMeasure: Bool { world.canMeasure }

    /// What the connection usually delivers, in bits per second, from the earlier measurements.
    var usual: Double? {
        speed.flatMap { history.usual(before: $0) }
    }

    /// Measures the connection: down first, then up. While it runs, what goes through the line is
    /// read four times a second, which is what moves the dial; that clock only lasts as long.
    func measure() {
        guard world.canMeasure, !isMeasuring else { return }
        phase = .measuring(down: 0, up: 0)
        live = Live()
        counted = nil
        ticks = 0
        let run = world.measure()
        cancelMeasuring = run.cancel
        follow = context.sample(every: 0.25, "Follows the measurement of the connection") { [weak self] in self?.count() }
        Task { [weak self, world] in
            // What the link says about itself, read once: it does not change in fifteen seconds.
            let path = await world.path()
            self?.live.link = path.link
            self?.live.gateway = path.gateway
        }
        Task { [weak self] in
            let result = await run.result()
            self?.finish(result)
        }
    }

    func cancelMeasure() {
        cancelMeasuring?()
    }

    private func count() {
        let totals = world.traffic(), now = ProcessInfo.processInfo.systemUptime
        defer { counted = (totals.received, totals.sent, now) }
        guard let counted, now > counted.at, totals.received >= counted.received, totals.sent >= counted.sent, isMeasuring else { return }
        let seconds = now - counted.at
        let down = Double(totals.received - counted.received) * 8 / seconds, up = Double(totals.sent - counted.sent) * 8 / seconds
        phase = .measuring(down: down, up: up)
        live.down.append(down)
        live.up.append(up)
        // Every half second the router is asked as well: how it answers while the line is
        // idle, and how while it is busy, tells whose part of the way slows down.
        ticks += 1
        guard ticks % 2 == 0, let gateway = live.gateway else { return }
        let isBusy = max(down, up) > 1_000_000
        live.asked += 1
        Task { [weak self, world] in
            let answer = await world.echo(gateway)
            guard let self, isMeasuring else { return }
            guard let answer else { return live.lost += 1 }
            if isBusy { live.routerBusy.append(answer * 1000) } else { live.routerIdle.append(answer * 1000) }
        }
    }

    private func finish(_ result: SpeedResult?) {
        follow?.release()
        follow = nil
        cancelMeasuring = nil
        guard var result else { return phase = .failed }
        phase = .idle
        // What only this Mac saw goes into the result: its link, its router, and the run itself.
        result.link = live.link
        if live.asked > 0 {
            result.router = RouterProbe(idle: Spread(live.routerIdle), loaded: Spread(live.routerBusy), asked: live.asked, lost: live.lost)
        }
        if live.down.count >= 4 { result.trace = SpeedTrace(down: live.down, up: live.up) }
        speed = result
        history.add(result)
        if isLive { try? speeds.save(history) }
        context.host.acknowledge()
    }

    // MARK: Looking

    /// Everything the last look found, whatever is searched for.
    private var present: [Device] {
        if case .devices(let devices) = look { devices } else { [] }
    }

    /// The devices that are here, and match what is searched for.
    var devices: [Device] { present.filter(matches) }
    /// The devices that were here before, likewise.
    var absent: [Device] { away.filter(matches) }
    var total: Int { present.count }

    /// macOS keeps the hardware addresses from apps, and without root access there is nobody to
    /// ask for them: only the devices that answer are seen, and none of them can be told apart
    /// from another one tomorrow.
    var isPartial: Bool {
        let others = present.filter { $0.kind != .thisMac }
        return !others.isEmpty && others.allSatisfy { $0.mac == nil }
    }

    private func matches(_ device: Device) -> Bool {
        let needle = search.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty || ([device.title, device.name, device.kind.title, device.ip, device.mac, device.vendor, device.announcement, device.model] + device.offers)
            .contains { $0?.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    func scan() {
        guard !isLooking else { return }
        isLooking = true
        lookedAt = world.now()
        Task { [weak self, world] in
            let look = await world.scan()
            self?.take(look)
        }
    }

    private func take(_ look: Look) {
        isLooking = false
        guard case .devices(let devices) = look else {
            (selected, away) = (nil, [])
            return self.look = look
        }
        let met = known.meet(devices, at: world.now())
        self.look = .devices(met)
        away = known.away(from: met, at: world.now())
        if isLive { try? store.save(known) }
        // What a closer look found belongs to the device as it was; one that left is known no longer.
        services = services.filter { id, _ in met.contains { $0.id == id } }
        if selection == nil { selected = nil }
        if hasBarred { Task { [weak self] in await self?.fence() } }
    }

    // MARK: One device

    var selection: Device? {
        selected.flatMap { id in (present + away).first { $0.id == id } }
    }

    /// Picks a device, or lets go of the one that is picked.
    func select(_ id: Device.ID?) {
        selected = selected == id ? nil : id
        stopRenaming()
        if pinging?.device != selected, pinging?.isRunning == false { pinging = nil }
    }

    func setDetails(_ isOn: Bool) {
        settings.showsDetails = isOn
        if isLive { try? preferences.save(settings) }
    }

    /// Asks a device five times in a row how long it takes to answer.
    func ping(_ device: Device) {
        guard pinging?.isRunning != true, device.kind != .thisMac else { return }
        pinging = Pinging(device: device.id)
        Task { [weak self, world] in
            await world.ping(device.ip) { answer in
                Task { @MainActor in
                    guard self?.pinging?.device == device.id else { return }
                    self?.pinging?.answers.append(answer)
                }
            }
            // The answers come over as they are measured; the last word comes after them.
            await MainActor.run { self?.finishPing(of: device) }
        }
    }

    private func finishPing(of device: Device) {
        guard pinging?.device == device.id else { return }
        pinging?.isRunning = false
        let answers = (pinging?.answers ?? []).compactMap { $0 }
        guard let quickest = answers.min(), let slowest = answers.max() else {
            return show(Headline(title: "\(device.title) keeps silent.", detail: "It is there, and does not answer that question. Phones do that on purpose."))
        }
        let lost = (pinging?.answers.count ?? 0) - answers.count
        show(Headline(title: "\(device.title) answers in \(Latency.text(quickest)).",
                      detail: (answers.count > 1 ? "Between \(Latency.text(quickest)) and \(Latency.text(slowest))" : "One answer") + (lost > 0 ? ", \(lost) of \(answers.count + lost) lost." : ", none lost.")))
    }

    /// Looks at what one device offers.
    func lookCloser(at device: Device) {
        guard !lookingCloser.contains(device.id) else { return }
        lookingCloser.insert(device.id)
        Task { [weak self, world] in
            let found = await world.services(device.ip)
            self?.lookingCloser.remove(device.id)
            self?.services[device.id] = found
            self?.show(found.isEmpty
                ? Headline(title: "\(device.title) keeps every door shut.", detail: "None of the usual services answers.")
                : Headline(title: "\(device.title) offers \(found.count == 1 ? "one thing" : "\(found.count) things").", detail: found.prefix(3).map(\.title).joined(separator: " · ")))
        }
    }

    /// What can be opened on a device from here: what a closer look found, and before there
    /// was one, what the device announces itself.
    func doors(of device: Device) -> [Service] {
        (services[device.id] ?? Service.known.filter { device.offers.contains($0.title) }).filter { $0.scheme != nil }
    }

    func open(_ service: Service, on device: Device) {
        if let address = service.address(on: device.ip) { world.open(address) }
    }

    /// The text field at the bottom takes the name; Return keeps it, Escape leaves it as it was.
    func startRenaming(_ device: Device) {
        renaming = device.id
        draft = device.label ?? ""
        // The headline asks for the name now; whatever it was saying before has been read.
        noticeEnd?.release()
        notice = nil
    }

    func stopRenaming() {
        renaming = nil
        draft = ""
    }

    /// Gives the device a name of the user's own; an empty one takes it away again.
    func keepName() {
        if let device = selection, renaming == device.id { name(device, draft) }
        stopRenaming()
    }

    /// Gives a device a name without going through the text field.
    func name(_ device: Device, _ label: String) {
        guard let mac = device.mac else { return }
        known.name(mac, label)
        remark()
    }

    /// Lets go of a device that is away, with everything that was known about it.
    func forget(_ device: Device) {
        guard let mac = device.mac else { return }
        known.forget(mac)
        if selected == device.id { select(device.id) }
        remark()
        show(Headline(title: "\(device.title) is forgotten.", detail: "Should it come back, it is new."))
        if device.isBarred { Task { [weak self] in await self?.fence() } }
    }

    #if DEBUG
    /// Puts a measurement that is under way in place for a picture of it.
    func showRun(down: [Double], up: [Double]) {
        phase = .measuring(down: down.last ?? 0, up: up.last ?? 0)
        live = Live(down: down, up: up)
    }

    /// Puts answers and findings in place for a picture of them.
    func show(pinging: Pinging, services: [Device.ID: [Service]]) {
        self.pinging = pinging
        self.services = services
    }
    #endif

    // MARK: Shutting devices out

    private var hasBarred: Bool { !(known.barred ?? []).isEmpty }

    /// How many devices the user shut out, whether or not they are here right now.
    var barredCount: Int { known.barred?.count ?? 0 }

    /// Shuts a device out of this Mac, or lets it in again.
    func bar(_ device: Device, _ isBarred: Bool) {
        guard device.canBeBarred, let mac = device.mac else { return }
        known.bar(mac, isBarred)
        remark()
        Task { [weak self] in
            await self?.fence()
            self?.say(device, isBarred: isBarred)
        }
    }

    /// Lets every device in again.
    func letAllIn() {
        known.barred = nil
        remark()
        Task { [weak self] in await self?.fence() }
    }

    private func say(_ device: Device, isBarred: Bool) {
        guard isBarred else { return show(Headline(title: "\(device.title) is let in again.", detail: "It can reach this Mac as before.")) }
        if isFenced {
            show(Headline(title: "\(device.title) is shut out.", detail: "It can start nothing with this Mac. On the network itself it goes on as before."))
        } else if context.host.root != .on {
            show(Headline(title: "Shutting a device out takes root access.", detail: "With it, \(device.title) is shut out at once.", isAlert: true,
                          offer: context.host.unlock { [weak self] in self?.bar(device, true) }))
        } else {
            show(Headline(title: "\(device.title) could not be shut out.", detail: "The packet filter of macOS did not take the rule, or another program has rules of its own in it.", isAlert: true))
        }
    }

    /// What is known about the devices changed: the list shows it at once.
    private func remark() {
        if isLive { try? store.save(known) }
        guard case .devices(let devices) = look else { return }
        look = .devices(devices.map(known.marked))
        away = known.away(from: devices, at: world.now())
    }

    /// Stands the fence around every address of every device that is shut out, or takes it down.
    /// The addresses come from the helper's own tables, by hardware address: a device is its
    /// hardware, whatever addresses it has today.
    private func fence() async {
        let barred = Set(known.barred ?? [])
        guard !barred.isEmpty else { return lift() }
        // Looked up again while the fence stands: a device that comes back under another
        // address is shut out again within half a minute.
        if watch == nil {
            watch = context.sample(every: Self.vigilance, "Keeps \(barred.count == 1 ? "a device" : "\(barred.count) devices") shut out", always: true) { [weak self] in
                Task { await self?.fence() }
            }
        }
        guard context.host.root == .on, let tables = await world.tables() else { return isFenced = false }
        let entries = Set((tables.neighbors + tables.others).filter { barred.contains($0.mac) && !$0.isOwn }.map { Barred(address: $0.ip, interface: $0.interface) })
        // None of them is here right now: nothing to stand a fence around, and nothing gets in.
        guard !entries.isEmpty else { return drop() }
        guard entries != fenced || !isFenced else { return }
        if line == nil {
            line = world.connect { [weak self] in Task { @MainActor in self?.lost() } }
        }
        let answer = await line?.send(.fence(entries.sorted { ($0.interface, $0.address) < ($1.interface, $1.address) }.prefix(Fence.limit).map { $0 }))
        isFenced = answer?.isFenced == true
        fenced = isFenced ? entries : []
        if !isFenced { drop() }
    }

    /// Nobody is shut out any more: no fence, no line, no clock.
    private func lift() {
        watch?.release()
        watch = nil
        drop()
    }

    private func drop() {
        line?.close()
        line = nil
        isFenced = false
        fenced = []
    }

    /// The helper took the fence down, or is gone.
    private func lost() {
        guard line != nil else { return }
        line = nil
        isFenced = false
        fenced = []
        if hasBarred { show(Headline(title: "The fence is down.", detail: "Root access went away. Shut-out devices can reach this Mac until it is back.", isAlert: true)) }
    }

    private func show(_ headline: Headline) {
        notice = headline
        noticeEnd?.release()
        noticeEnd = context.after(headline.isAlert ? 8 : 5) { [weak self] in self?.notice = nil }
    }

    func copy(_ text: String, as what: String) {
        world.copy(text)
        show(Headline(title: "\(what) copied.", detail: text))
    }

    /// Copies the devices that are listed, with everything known about each, as a table.
    func copyList() {
        let devices = self.devices + absent
        guard !devices.isEmpty else { return }
        world.copy(devices.table)
        show(Headline(title: "List copied.", detail: devices.count == 1 ? "1 device, as a table to paste." : "\(devices.count) devices, as a table to paste."))
    }

    func openSettings() {
        world.openSettings()
    }

    /// Opens the lock and looks again: with root access nobody is missed.
    var unlock: Headline.Offer { context.host.unlock { [weak self] in self?.scan() } }
}

/// An answer time, the way it is said: "0.4 ms", "3.2 ms", "48 ms".
enum Latency {
    static func text(_ seconds: TimeInterval) -> String {
        let milliseconds = seconds * 1000
        return milliseconds < 10 ? String(format: "%.1f ms", milliseconds) : "\(Int(milliseconds.rounded())) ms"
    }
}
