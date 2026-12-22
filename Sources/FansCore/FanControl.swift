import Foundation
import Hardware

/// What the fans are asked to do. Speeds are shares of each fan's own range: 0 is the slowest it
/// can turn, 1 the fastest. Nothing here is in revolutions, because no two fans have the same.
public enum FanPlan: Codable, Equatable, Sendable {
    /// One fixed share for all of them.
    case level(Double)
    /// A fixed share for each fan. One that is not named goes by the last that is.
    case levels([Double])
    /// The share follows the hottest sensor: straight lines between the points.
    case curve([Point])

    public struct Point: Codable, Equatable, Sendable {
        /// Degrees Celsius.
        public let heat: Double
        public let share: Double

        public init(heat: Double, share: Double) {
            self.heat = heat
            self.share = share
        }
    }

    /// Moves air well before macOS would, and gives everything from 90 °C on.
    public static let cool = FanPlan.curve([.init(heat: 50, share: 0.15), .init(heat: 65, share: 0.4), .init(heat: 80, share: 0.75), .init(heat: 90, share: 1)])

    /// Whether the plan is one the helper carries out: finite numbers in their ranges, and a
    /// curve of a few points that goes up with the heat.
    public var isValid: Bool {
        switch self {
        case .level(let share):
            return (0...1).contains(share)
        case .levels(let shares):
            return (1...8).contains(shares.count) && shares.allSatisfy((0...1).contains)
        case .curve(let points):
            guard (2...8).contains(points.count), points.allSatisfy({ (0...1).contains($0.share) && (20...110).contains($0.heat) }) else { return false }
            return zip(points, points.dropFirst()).allSatisfy { $0.heat < $1.heat && $0.share <= $1.share }
        }
    }

    /// The share the plan asks of a fan at a temperature.
    public func share(at heat: Double, of fan: Int = 0) -> Double {
        switch self {
        case .level(let share):
            return share
        case .levels(let shares):
            return shares.indices.contains(fan) ? shares[fan] : shares.last ?? 1
        case .curve(let points):
            guard let first = points.first, let last = points.last else { return 1 }
            if heat <= first.heat { return first.share }
            if heat >= last.heat { return last.share }
            let upper = points.firstIndex { $0.heat >= heat } ?? points.count - 1
            let low = points[max(upper - 1, 0)], high = points[upper]
            return low.share + (high.share - low.share) * (heat - low.heat) / (high.heat - low.heat)
        }
    }
}

/// Where the fans stand.
public struct FanReport: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// macOS runs the fans.
        case system
        /// Forcequitter holds them at a plan.
        case held
        /// No temperature can be read, so the fans are not touched: they could not be guarded.
        case noSensors
        /// A fan does not turn the way it was told to. macOS has them all again.
        case stuck
        /// This Mac did not hand over its fans, or took them back.
        case refused
    }

    public var state: State
    /// Revolutions per minute asked of each fan. Empty unless held.
    public var targets: [Double]
    /// The heat asks for more air than the plan does of at least one fan, and gets it.
    public var isGuarding: Bool
    /// The hottest sensor that is watched, in degrees Celsius.
    public var hottest: Double?
    /// For a refusal: at which step, and what the controller answered. Macs differ, and this
    /// is what tells one refusal from another.
    public var detail: String?

    public init(state: State, targets: [Double] = [], isGuarding: Bool = false, hottest: Double? = nil, detail: String? = nil) {
        self.state = state
        self.targets = targets
        self.isGuarding = isGuarding
        self.hottest = hottest
        self.detail = detail
    }
}

/// Takes the fans over from macOS and gives them back. Runs inside the helper, as root.
///
/// The rules below are not settings. They hold for every plan, because they are applied here and
/// not in the app:
/// - Without a temperature to watch, the fans are not touched.
/// - From 85 °C on the fans turn at least as fast as the heat demands, whatever the plan says.
/// - At 95 °C they give everything they have, at once.
/// - Every value is checked by reading it back. A Mac that does not take one keeps its fans, and
///   one whose fans do not turn as told gets them back: macOS then cools it as Apple built it to.
///
/// Not safe to share between threads; the helper uses it from its one serial queue only.
public final class FanControl: @unchecked Sendable {
    /// At this temperature the fans run at full speed.
    public static let limit = 95.0
    /// From here on a floor under the plan rises with the heat.
    public static let floorStart = 85.0
    /// A new share is only written when it differs by this much, so the fans do not hunt.
    private static let step = 0.03
    /// How many looks a fan has to come up to its speed.
    private static let patience = 8

    private let bus: any SensorControl
    private let thermometer: Thermometer
    private let pause: (TimeInterval) -> Void
    /// What is asked for. The one that wants the most air wins.
    private var plans: [FanPlan] = []
    /// The heat the plans go by, evened out.
    private var calm: Double?
    /// The share each fan was last set to.
    private var shares: [Double] = []
    /// How many looks in a row each fan turned far slower than it was told to.
    private var lags: [Int] = []
    /// Whether the switch that makes macOS let go of the fans was set by us.
    private var isUnlocked = false
    private var last = FanReport(state: .system)
    /// What stood in the way of the last step that failed.
    private var complaint: String?

    /// - Parameter pause: Waits between attempts while macOS lets go of the fans.
    public init(bus: any SensorControl, pause: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.bus = bus
        thermometer = Thermometer(bus: bus)
        self.pause = pause
    }

    public var isHeld: Bool { !plans.isEmpty }

    /// The hottest of the sensors that matter for the fans.
    private var hottest: Double? {
        let temperatures = thermometer.temperatures()
        return [temperatures.processor, temperatures.graphics].compactMap { $0 }.max()
    }

    /// The speed range of every fan, or nil if this Mac's fans cannot be set the way we know.
    private var ranges: [ClosedRange<Double>]? {
        let count = thermometer.fanCount
        guard count > 0 else { return nil }
        let ranges = (0..<count).compactMap { index -> ClosedRange<Double>? in
            guard bus.read("F\(index)Md")?.type == "ui8 ", let target = bus.read("F\(index)Tg"), ["flt ", "fpe2"].contains(target.type),
                  let low = bus.read("F\(index)Mn")?.number, let high = bus.read("F\(index)Mx")?.number, low >= 0, high > low else { return nil }
            return low...high
        }
        return ranges.count == count ? ranges : nil
    }

    /// The floor under every plan: nothing while the Mac is cool enough, full speed at the limit.
    public static func floor(at heat: Double) -> Double {
        min(max((heat - floorStart) / (limit - floorStart), 0), 1)
    }

    /// Evens out the heat the plans go by. A core that flares up for a second is not worth a gust
    /// of air, so it follows quickly on the way up and slowly on the way down. At the limit the
    /// heat counts as it is.
    private func follow(_ heat: Double) -> Double {
        let next = heat < Self.limit ? calm.map { $0 + (heat - $0) * (heat > $0 ? 0.25 : 0.06) } ?? heat : heat
        calm = next
        return next
    }

    public func report() -> FanReport {
        var report = last
        report.hottest = hottest
        return report
    }

    /// Takes the fans over and sets them to whatever of the plans asks for the most air.
    @discardableResult
    public func hold(_ plans: [FanPlan]) -> FanReport {
        // Refused before anything was written: fans we do not hold stay exactly as they are.
        complaint = nil
        let isSane = !plans.isEmpty && plans.allSatisfy(\.isValid)
        guard isSane, let ranges else {
            complaint = isSane ? "the fans' keys are not the ones known" : "the plan makes no sense"
            return isHeld ? settle(.refused) : leave(.refused)
        }
        guard let heat = hottest else { return isHeld ? settle(.noSensors) : leave(.noSensors) }
        // Apple silicon has a switch that tells macOS's own fan control to stand back. Until it
        // has, the mode of a fan cannot be changed, so that gets a few attempts.
        var attempts = 1
        if !isHeld, bus.read("Ftst") != nil {
            if let refusal = bus.refusal(writing: [1], to: "Ftst") {
                complaint = "asking macOS to let go: \(refusal)"
                return settle(.refused)
            }
            isUnlocked = true
            attempts = 30
        }
        for index in ranges.indices where bus.read("F\(index)Md")?.number != 1 {
            guard take(index, attempts: attempts) else { return settle(.refused) }
        }
        self.plans = plans
        shares = []
        return apply(at: heat, ranges: ranges)
    }

    /// Looks after held fans: the guard against heat, the plan, and fans that fell back to macOS.
    @discardableResult
    public func tick() -> FanReport {
        guard isHeld else { return report() }
        guard let ranges else { return settle(.refused) }
        guard let heat = hottest else { return settle(.noSensors) }
        // After sleep the controller starts over with the fans in macOS's hands.
        for index in ranges.indices where bus.read("F\(index)Md")?.number != 1 {
            guard take(index, attempts: 1) else { return settle(.refused) }
            shares = []
        }
        if let index = lagging(ranges) {
            complaint = "Fan \(index + 1) turns at \(Int(bus.read("F\(index)Ac")?.number ?? 0)) rpm instead of \(Int(last.targets[index]))."
            return settle(.stuck)
        }
        return apply(at: heat, ranges: ranges)
    }

    /// The first fan that has not come up to its speed for a good while: blocked, broken, or in
    /// somebody else's hands. A fan that does not tell its speed is not judged.
    private func lagging(_ ranges: [ClosedRange<Double>]) -> Int? {
        guard last.targets.count == ranges.count else { return nil }
        if lags.count != ranges.count { lags = [Int](repeating: 0, count: ranges.count) }
        for (index, target) in last.targets.enumerated() {
            lags[index] = bus.read("F\(index)Ac")?.number.map { $0 < target * 0.7 } == true ? lags[index] + 1 : 0
        }
        return lags.firstIndex { $0 >= Self.patience }
    }

    /// Gives the fans back to macOS. Safe to call when they were never taken.
    @discardableResult
    public func release() -> FanReport {
        settle(.system)
    }

    /// Writes a number and waits until the controller shows it.
    private func set(_ key: String, _ bytes: [UInt8], isSet: (Double) -> Bool) -> String? {
        bus.commit(bytes, to: key, pause: pause) { $0.number.map(isSet) == true }
    }

    private func take(_ index: Int, attempts: Int) -> Bool {
        for attempt in 0..<attempts {
            guard let refusal = set("F\(index)Md", [1], isSet: { $0 == 1 }) else { return true }
            complaint = "fan \(index + 1), manual mode: \(refusal)"
            if attempt + 1 < attempts { pause(0.1) }
        }
        return false
    }

    private func apply(at heat: Double, ranges: [ClosedRange<Double>]) -> FanReport {
        let calm = follow(heat), floor = Self.floor(at: calm)
        if shares.count != ranges.count { shares = [Double](repeating: -1, count: ranges.count) }
        var targets: [Double] = [], isGuarding = false
        for (index, range) in ranges.enumerated() {
            let wish = plans.map { $0.share(at: calm, of: index) }.max() ?? 0, share = max(wish, floor), current = shares[index]
            if floor > wish { isGuarding = true }
            // Only by a real step, except for the last one to full speed.
            let next = abs(share - current) >= Self.step || share >= 1 ? share : current
            let speed = (range.lowerBound + (range.upperBound - range.lowerBound) * next).rounded()
            if next != current {
                guard let type = bus.read("F\(index)Tg")?.type, let bytes = SensorValue.encode(speed, as: type) else { return settle(.refused) }
                if let refusal = set("F\(index)Tg", bytes, isSet: { abs($0 - speed) < 1 }) {
                    complaint = "fan \(index + 1), speed \(Int(speed)): \(refusal)"
                    return settle(.refused)
                }
                shares[index] = next
            }
            targets.append(speed)
        }
        last = FanReport(state: .held, targets: targets, isGuarding: isGuarding, hottest: heat)
        return last
    }

    private func leave(_ state: FanReport.State) -> FanReport {
        last = FanReport(state: state, hottest: hottest, detail: [.refused, .stuck].contains(state) ? complaint : nil)
        return last
    }

    /// Hands every fan that is not in macOS's hands back to it, and remembers why.
    private func settle(_ state: FanReport.State) -> FanReport {
        for index in 0..<thermometer.fanCount where bus.read("F\(index)Md")?.number != 0 {
            // Giving back is tried again if it does not show, since it must not be left undone.
            var tries = 1
            while set("F\(index)Md", [0], isSet: { $0 == 0 }) != nil, tries < 3 { tries += 1 }
        }
        if isUnlocked {
            _ = bus.write("Ftst", [0])
            isUnlocked = false
        }
        plans = []
        calm = nil
        shares = []
        lags = []
        return leave(state)
    }
}
