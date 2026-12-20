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

/// Helper side of the fans: carries out the calls and keeps the lease.
public final class FanKeeper: @unchecked Sendable {
    private let control: FanControl?
    private let lease: Lease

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
            let report = control.hold(plan)
            if report.state == .held { lease.begin(for: peer) } else { lease.end() }
            return report
        case .release:
            lease.end()
            return control.report()
        case .report:
            return control.report()
        }
    }
}
