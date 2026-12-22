import FansCore
import ForcequitterKit
import Foundation
import Hardware
import ModuleKit
import Observation

/// What the user can ask of the fans.
enum FanPreset: String, CaseIterable, Sendable {
    /// macOS runs the fans, as it does on a Mac without Forcequitter.
    case system
    /// As slow as they turn, for as long as the heat allows it.
    case quiet
    /// Starts earlier than macOS and keeps the Mac cooler.
    case cool
    /// Everything the fans have.
    case full
    /// The speeds the user set by hand.
    case own

    var title: String {
        switch self {
        case .system: "macOS"
        case .quiet: "Quiet"
        case .cool: "Cool"
        case .full: "Full"
        case .own: "Manual"
        }
    }
}

/// The speeds the user set by hand, for each fan a share of what it can do. Remembered between
/// launches. That they are in use is not, on purpose: a restart always begins with macOS in control.
struct FanSpeeds: Codable, Equatable, Sendable {
    private(set) var shares: [Double]

    private static let usual = 0.4, most = 8

    init(_ shares: [Double] = []) {
        self.shares = shares.isEmpty ? [Self.usual] : shares.prefix(Self.most).map { min(max($0, 0), 1) }
    }

    /// Whatever the file says, what comes out can be used. A file from before every fan had a
    /// speed of its own knows one for all of them.
    init(from decoder: any Decoder) throws {
        let shares = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([Double].self, forKey: .shares)
        let level = try decoder.container(keyedBy: Former.self).decodeIfPresent(Double.self, forKey: .level)
        self.init(shares ?? level.map { [$0] } ?? [])
    }

    private enum Former: String, CodingKey { case level }

    /// A fan that has no share goes by the last that has one, as it does in the plan.
    subscript(fan: Int) -> Double {
        get { shares.indices.contains(fan) ? shares[fan] : shares[shares.count - 1] }
        set {
            guard (0..<Self.most).contains(fan) else { return }
            while shares.count <= fan { shares.append(shares[shares.count - 1]) }
            shares[fan] = min(max(newValue, 0), 1)
        }
    }

    var plan: FanPlan { .levels(shares) }
}

extension Fan {
    /// A speed as a share of what this fan can do: 0 is the slowest it turns, 1 the fastest.
    func share(of speed: Double) -> Double {
        maximum > minimum ? min(max((speed - minimum) / (maximum - minimum), 0), 1) : 0
    }

    func speed(at share: Double) -> Double {
        (minimum + (maximum - minimum) * share).rounded()
    }
}

/// State and behaviour behind the fans.
@MainActor
@Observable
public final class FansModel {
    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World: Sendable {
        /// Speeds and the hottest sensor. Reading needs no root.
        var read: @Sendable () async -> (fans: [Fan], heat: Double?)
        /// Opens a line; the helper holds the fans for as long as it is up.
        var connect: @Sendable (_ onLoss: @escaping @Sendable () -> Void) -> HelperLine<FansCall>? = { HelperLine.open(onLoss: $0) }
        /// One question to the helper without a line of its own.
        var ask: @Sendable (FansCall) async -> FanReport? = { await HelperLine.ask($0) }

        /// The world as it is.
        static func real() -> World {
            let thermometer = Lazy { SystemSensors().map(Thermometer.init) }
            return World(read: {
                await background {
                    guard let thermometer = thermometer.value else { return ([], nil) }
                    let heat = thermometer.temperatures()
                    return (thermometer.fans(), [heat.processor, heat.graphics].compactMap { $0 }.max())
                }
            })
        }
    }

    /// Who has the fans while this module leaves them alone.
    enum Holder: Sendable {
        /// Another part of Forcequitter, over a line of its own: a boost.
        case boost
        /// A program that is none of ours.
        case stranger
    }

    private(set) var preset = FanPreset.system
    private(set) var own = FanSpeeds()
    /// A hand is on a slider: the fans follow once it lets go, the diagram right away.
    private(set) var isShaping = false
    private(set) var fans: [Fan] = []
    private(set) var heat: Double?
    /// What the helper asks of each fan right now, and whether the heat asks for more than the preset.
    private(set) var report: FanReport?
    private(set) var holder: Holder?
    private(set) var isBusy = false
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored private let world: World
    @ObservationIgnored let context: ModuleContext
    @ObservationIgnored private let store: Store<FanSpeeds>
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var line: HelperLine<FansCall>?
    @ObservationIgnored private var noticeEnd: Hold?
    /// What was asked for while the helper was still busy with the wish before.
    @ObservationIgnored private var next: FanPreset?
    /// Tells apart the line that is open now from one that was closed before its loss was reported.
    @ObservationIgnored private var generation = 0

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: .real(), isLive: true)
    }

    init(context: ModuleContext, world: World, isLive: Bool) {
        self.context = context
        self.world = world
        self.isLive = isLive
        store = Store(file: context.directory.appending(path: "fans.json"))
        if isLive { own = store.load() ?? FanSpeeds() }
    }

    // MARK: Lifecycle

    public func start() {
        context.sample(every: 2, "Reads fan speeds every 2 s") { [weak self] in self?.look() }
    }

    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            // Nobody holds a slider that is out of sight: what it was moved to counts.
            letGo()
            noticeEnd?.release()
            return notice = nil
        }
        look()
    }

    /// Hangs up, which is all it takes: the helper gives the fans back when the line ends.
    public func stop() {
        generation += 1
        line?.close()
        line = nil
        preset = .system
        report = nil
        next = nil
        isShaping = false
    }

    // MARK: Presets

    func plan(for preset: FanPreset) -> FanPlan? {
        switch preset {
        case .system: nil
        case .quiet: .level(0)
        case .cool: .cool
        case .full: .level(1)
        case .own: own.plan
        }
    }

    /// What the diagram draws: what the fans go by, or already what a hand is about to set. Nil
    /// while somebody decides whose plan is not known.
    var shownPlan: FanPlan? {
        isShaping ? own.plan : plan(for: preset) ?? (holder == .boost ? .cool : nil)
    }

    func choose(_ wanted: FanPreset) {
        if wanted != .own { isShaping = false }
        guard let plan = plan(for: wanted) else {
            stop()
            return look()
        }
        guard context.host.root == .on else {
            isShaping = false
            return show(Headline(title: "Fans need root access.", detail: "Reading works for anyone, setting a speed does not.", isAlert: true,
                                 offer: context.host.unlock { [weak self] in self?.choose(wanted) }))
        }
        // The helper is still at the last wish: this one follows.
        guard !isBusy else { return next = wanted }
        if line == nil {
            generation += 1
            let generation = generation
            line = world.connect { [weak self] in Task { @MainActor in self?.lost(generation) } }
        }
        guard let line else {
            isShaping = false
            return show(Headline(title: "The helper is out of reach.", detail: "Turn root access off and on again.", isAlert: true))
        }
        isBusy = true
        let generation = generation
        Task {
            let report = await line.send(.hold(plan))
            isBusy = false
            // If it was called off meanwhile, the line is gone and macOS has the fans.
            if generation == self.generation {
                guard let report, report.state == .held else {
                    stop()
                    show(Self.explanation(for: report))
                    return look()
                }
                preset = wanted
                self.report = report
                // A hand that went on meanwhile still has to let go.
                if own.plan == plan { isShaping = false }
            }
            let following = next
            next = nil
            following.map(choose) ?? look()
        }
    }

    // MARK: Sliders

    /// Where the slider of a fan stands: where it was put, or where macOS or a preset has the fan.
    func position(of fan: Int) -> Double {
        if isShaping || preset == .own { return own[fan] }
        guard fans.indices.contains(fan) else { return 0 }
        return fans[fan].share(of: target(of: fan) ?? fans[fan].speed)
    }

    /// The speed a fan is on its way to, if that is known.
    func target(of fan: Int) -> Double? {
        if isShaping, fans.indices.contains(fan) { return fans[fan].speed(at: own[fan]) }
        return report.flatMap { $0.targets.indices.contains(fan) ? $0.targets[fan] : nil }
    }

    /// A hand moves the slider of one fan. That takes all of them over: the others stay as fast
    /// as they are.
    func move(_ fan: Int, to share: Double) {
        guard fans.indices.contains(fan) else { return }
        if !isShaping, preset != .own { own = FanSpeeds(fans.indices.map(position)) }
        isShaping = true
        // In steps of 50 rpm, which nobody can hear and everybody can read. The ends stay the ends.
        own[fan] = (0.001..<0.999).contains(share) ? fans[fan].share(of: (fans[fan].speed(at: share) / 50).rounded() * 50) : share
    }

    /// The hand let go: the fans follow.
    func letGo() {
        guard isShaping else { return }
        useOwn()
    }

    /// Runs all fans at the same share of what each can do.
    func level(_ share: Double) {
        own = FanSpeeds([share])
        useOwn()
    }

    private func useOwn() {
        if isLive { try? store.save(own) }
        choose(.own)
    }

    /// The line went down while fans were held: the helper took them back, or it is gone. Either
    /// way macOS has the fans. What is left to do is to find out why and say so.
    private func lost(_ generation: Int) {
        guard generation == self.generation, line != nil else { return }
        stop()
        Task {
            let report = await world.ask(.report)
            show([.noSensors, .stuck, .refused].contains(report?.state)
                 ? Self.explanation(for: report)
                 : Headline(title: "macOS has the fans again.", detail: "The helper stopped, and what it held went back.", isAlert: true))
            look()
        }
    }

    static func explanation(for report: FanReport?) -> Headline {
        switch report?.state {
        case .noSensors:
            Headline(title: "No temperature to watch.", detail: "Without one the fans cannot be guarded, so they stay with macOS.", isAlert: true)
        case .stuck:
            Headline(title: "A fan does not follow.", detail: (report?.detail ?? "It turns far too slowly.") + " macOS has them again.", isAlert: true)
        case .refused:
            Headline(title: "This Mac keeps its fans to itself.",
                     detail: report?.detail.map { "macOS stays in control. Refused at \($0)." } ?? "It did not take the speed. macOS stays in control.", isAlert: true)
        default:
            Headline(title: "The helper did not answer.", detail: "Turn root access off and on again.", isAlert: true)
        }
    }

    // MARK: Internals

    private func look() {
        let line = line, isRooted = context.host.root == .on
        // The model may be gone by the time the controller has answered.
        Task { [weak self, world] in
            let reading = await world.read(), isHeld = reading.fans.contains(where: \.isHeld)
            // The helper is only asked where there is something to learn from it.
            let report = line != nil ? await line?.send(.report) : isHeld && isRooted ? await world.ask(.report) : nil
            guard let self else { return }
            fans = reading.fans
            heat = reading.heat
            if preset != .system {
                if let report, report.state == .held { self.report = report }
                holder = nil
            } else if line == nil {
                holder = !isHeld ? nil : report?.state == .held ? .boost : .stranger
            }
        }
    }

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeEnd?.release()
        noticeEnd = context.after(8) { [weak self] in self?.notice = nil }
    }
}
