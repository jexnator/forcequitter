import ForcequitterKit
import Foundation
import Hardware

/// Where a discharge stands.
public struct DrainReport: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// The adapter powers the Mac, as usual.
        case idle
        /// The Mac runs on its battery although it is plugged in.
        case draining
        /// The level asked for is reached. The adapter is back on.
        case done
        /// The battery got warm. The adapter is back on.
        case warm
        /// The lid is closed: without its adapter the Mac would fall asleep. The adapter is back on.
        case shut
        /// This Mac did not let go of its power adapter.
        case refused
    }

    public var state: State
    /// The level the discharge runs down to, in percent.
    public var target: Int?

    public init(state: State, target: Int? = nil) {
        self.state = state
        self.target = target
    }
}

/// Lets a plugged-in Mac run on its battery down to a level, to bring a full battery back into
/// the range it ages least in. Runs inside the helper, as root.
///
/// One switch of the controller is touched and nothing else: the one that tells the Mac to ignore
/// its power adapter. The rules hold for every request:
/// - Never below 20 percent.
/// - It ends by itself: at the level asked for, when the battery gets warm, when the lid closes.
/// - The switch is only believed once the Mac really runs on its battery.
public final class Drain: @unchecked Sendable {
    /// The range a discharge may end in, percent.
    public static let levels = 20...95
    /// Warmer than this and the adapter comes back.
    public static let warm = 45.0

    /// The switch as the firmware generations name it, with the bytes for adapter off and on.
    private static let switches: [(key: String, off: [UInt8], on: [UInt8])] = [("CHIE", [0x08], [0x00]), ("CH0I", [0x01], [0x00])]

    private let bus: any SensorControl
    private let charge: () -> Int?
    private let isOnBattery: () -> Bool
    private let isShut: () -> Bool
    private let pause: (TimeInterval) -> Void
    private let thermometer: Thermometer
    private var target: Int?
    private var checks = 0
    private var last = DrainReport(state: .idle)

    /// - Parameters:
    ///   - charge: The battery's level in percent; nil if there is no battery.
    ///   - isOnBattery: Whether the Mac draws from its battery right now.
    ///   - isShut: Whether the Mac would fall asleep without its adapter.
    ///   - pause: Waits while the controller carries a write out.
    public init(bus: any SensorControl, charge: @escaping () -> Int? = { Battery.reading()?.charge }, isOnBattery: @escaping () -> Bool = { Battery.isOnBattery },
                isShut: @escaping () -> Bool = { Battery.isKeptAwakeByAdapter }, pause: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.bus = bus
        self.charge = charge
        self.isOnBattery = isOnBattery
        self.isShut = isShut
        self.pause = pause
        thermometer = Thermometer(bus: bus)
    }

    /// Whether this Mac has the switch at all. Any user may ask.
    public static func isOffered(by bus: any SensorBus) -> Bool {
        switches.contains { bus.read($0.key)?.bytes.count == 1 }
    }

    private var control: (key: String, off: [UInt8], on: [UInt8])? {
        Self.switches.first { bus.read($0.key)?.bytes.count == 1 }
    }

    public var isActive: Bool { target != nil }

    public func report() -> DrainReport { last }

    /// Switches the adapter off until the battery is down to `target`.
    public func start(to target: Int) -> DrainReport {
        // Refused before anything was written: a switch we did not flip stays exactly as it is.
        guard Self.levels.contains(target), let control, let charge = charge() else { return isActive ? settle(.refused) : leave(.refused) }
        guard charge > target else { return isActive ? settle(.done) : leave(.done, target: target) }
        guard (thermometer.temperatures().battery ?? 0) < Self.warm else { return isActive ? settle(.warm) : leave(.warm) }
        guard !isShut() else { return isActive ? settle(.shut) : leave(.shut) }
        guard bus.commit(control.off, to: control.key, pause: pause, isSet: { $0.bytes == control.off }) == nil else { return settle(.refused) }
        self.target = target
        checks = 0
        last = DrainReport(state: .draining, target: target)
        return last
    }

    /// Looks after a running discharge.
    public func tick() -> DrainReport {
        guard let target, let control else { return last }
        checks += 1
        guard let charge = charge() else { return settle(.refused) }
        if charge <= target || charge <= Self.levels.lowerBound { return settle(.done) }
        if (thermometer.temperatures().battery ?? 0) >= Self.warm { return settle(.warm) }
        if isShut() { return settle(.shut) }
        // The Mac had two looks' time to change over. If it still draws from the adapter, the
        // switch does not do here what it does elsewhere, and is put back.
        if checks >= 2, !isOnBattery() { return settle(.refused) }
        // Something else flipped the switch back: that is not ours to fight.
        if bus.read(control.key)?.bytes != control.off { return settle(.refused) }
        return last
    }

    /// Switches the adapter back on. Safe to call when nothing runs.
    @discardableResult
    public func stop() -> DrainReport {
        settle(.idle)
    }

    private func leave(_ state: DrainReport.State, target: Int? = nil) -> DrainReport {
        last = DrainReport(state: state, target: target)
        return last
    }

    /// Switches the adapter back on if it is off, and remembers why.
    private func settle(_ state: DrainReport.State) -> DrainReport {
        if let control, bus.read(control.key)?.bytes == control.off {
            var tries = 1
            while bus.commit(control.on, to: control.key, pause: pause, isSet: { $0.bytes == control.on }) != nil, tries < 3 { tries += 1 }
        }
        let reached = target
        target = nil
        return leave(state, target: state == .idle ? nil : reached)
    }
}

/// What the app may ask of the root helper for the battery. A level in percent is all that
/// crosses the wire.
public enum BatteryCall: HelperCall, Equatable {
    case drain(to: Int)
    case stop
    case report

    public typealias Reply = DrainReport
    public static let namespace = "battery"
}

/// Helper side of the battery: carries out the calls and keeps the lease.
public final class BatteryKeeper: @unchecked Sendable {
    private let drain: Drain?
    private let lease: Lease

    /// - Parameter seconds: How often a running discharge is looked after. A battery moves slowly.
    public init(drain: Drain?, queue: DispatchQueue, every seconds: TimeInterval = 10, directory: URL = URL(fileURLWithPath: "/var/run")) {
        self.drain = drain
        lease = Lease("battery", queue: queue, every: seconds, directory: directory) {
            drain?.tick().state == .draining
        } release: {
            if drain?.isActive == true { drain?.stop() }
        }
    }

    /// At helper start: a helper that died during a discharge left the adapter off.
    public func recover() {
        lease.recover { drain?.stop() }
    }

    /// Answers one call. Nil refuses it.
    public func answer(_ call: BatteryCall, from peer: Peer) -> DrainReport? {
        guard let drain else { return DrainReport(state: .refused) }
        switch call {
        case .drain(let target):
            guard Drain.levels.contains(target) else { return nil }
            let report = drain.start(to: target)
            if report.state == .draining { lease.begin(for: peer) } else { lease.end() }
            return report
        case .stop:
            lease.end()
            return drain.report()
        case .report:
            return drain.report()
        }
    }
}
