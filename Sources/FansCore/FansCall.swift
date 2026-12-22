import ForcequitterKit
import Foundation
import Hardware

/// What the app may ask of the root helper for the fans: hold a plan, let go, say how it stands.
/// No key, no speed in revolutions and no address ever crosses the wire.
public enum FansCall: HelperCall, Equatable {
    case hold(FanPlan)
    case release
    case report

    public typealias Reply = FanReport
    public static let namespace = "fans"
}

/// Helper side of the fans: carries out the calls and keeps the lease. Several may ask at once,
/// such as the fans' own page and a boost, each over a line of its own. The fans follow whoever
/// wants the most air, and go back to macOS with the last of them.
public final class FanKeeper: @unchecked Sendable {
    private let control: FanControl?
    private let lease: Lease
    private var plans: [ObjectIdentifier: FanPlan] = [:]

    /// - Parameters:
    ///   - bus: The controller; nil on a Mac that has none to open.
    ///   - queue: The helper's serial queue.
    ///   - seconds: How often held fans are looked after. The guard against heat must not be late.
    public init(bus: (any SensorControl)?, queue: DispatchQueue, every seconds: TimeInterval = 2, directory: URL = URL(fileURLWithPath: "/var/run")) {
        let control = bus.map { FanControl(bus: $0) }
        self.control = control
        lease = Lease("fans", queue: queue, every: seconds, directory: directory) {
            control?.tick().state == .held
        } release: {
            // Only what was taken is given back: another program's fan settings are not ours.
            if control?.isHeld == true { control?.release() }
        }
    }

    /// At helper start: a helper that died while holding fans left them forced. Back to macOS.
    public func recover() {
        lease.recover { control?.release() }
    }

    /// Answers one call. Nil refuses it.
    public func answer(_ call: FansCall, from peer: Peer) -> FanReport? {
        guard let control else { return FanReport(state: .refused) }
        switch call {
        case .hold(let plan):
            guard plan.isValid else { return nil }
            plans[ObjectIdentifier(peer)] = plan
            let report = control.hold(Array(plans.values))
            if report.state == .held {
                lease.join(peer) { [weak self, weak peer] in peer.map { self?.leave($0) } }
            } else {
                // Whoever asked knows by the answer, everybody else by losing the line.
                plans = [:]
                lease.end().filter { $0 !== peer }.forEach { $0.drop() }
            }
            return report
        case .release:
            leave(peer)
            return control.report()
        case .report:
            return control.report()
        }
    }

    private func leave(_ peer: Peer) {
        plans[ObjectIdentifier(peer)] = nil
        guard !plans.isEmpty else {
            lease.end()
            return
        }
        lease.leave(peer)
        control?.hold(Array(plans.values))
    }
}
