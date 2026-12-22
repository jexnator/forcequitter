import Darwin
import Foundation
import ProcessesCore
import TelemetryCore

/// Who keeps the fast cores busy. A program that is slowed down is still at work, only elsewhere:
/// what a boost wins shows on the fast cores and nowhere else. On a Mac whose cores are all alike,
/// all of them count.
public struct CoreLoad: Equatable, Sendable {
    /// How many there are.
    public let count: Int
    /// The Mac has slower cores as well.
    public let isMixed: Bool
    /// How many of them are busy, whoever with.
    public let busy: Double
    /// What each family takes of them, by the process it starts with.
    public let families: [pid_t: Double]

    public init(count: Int, isMixed: Bool = true, busy: Double, families: [pid_t: Double]) {
        self.count = count
        self.isMixed = isMixed
        self.busy = busy
        self.families = families
    }
}

/// Turns what processes have used so far into who is on the fast cores right now.
struct CoreTally {
    /// Seconds after which a look says nothing about now any more.
    static let memory: TimeInterval = 20

    private var last: (times: [pid_t: UInt64], at: TimeInterval)?
    private var load: CoreLoad?

    /// - Parameters:
    ///   - times: Nanoseconds each process has spent on the fast cores.
    ///   - busy: How many of the `count` fast cores were busy since the look before.
    ///   - isMixed: The Mac has slower cores as well.
    ///   - now: Seconds on a clock that never jumps.
    /// - Returns: Nil at the first look, which has nothing to compare with.
    mutating func add(_ times: [pid_t: UInt64], families: [pid_t: [pid_t]], busy: Double, of count: Int, isMixed: Bool = true,
                      at now: TimeInterval) -> CoreLoad? {
        let before = last.flatMap { now > $0.at && now - $0.at <= Self.memory ? $0 : nil }
        last = (times, now)
        guard let before else {
            load = nil
            return nil
        }
        let taken = families.mapValues { members in
            // Counted is who was there at both looks. A time that went down belongs to a new
            // process under an old number.
            members.reduce(0.0) { sum, pid in
                guard let time = times[pid], let earlier = before.times[pid], time >= earlier else { return sum }
                return sum + Double(time - earlier) / 1e9 / (now - before.at)
            }
        }
        // Evened out with the look before, so that the figures do not flicker.
        let next = CoreLoad(count: count, isMixed: isMixed, busy: load.map { ($0.busy + busy) / 2 } ?? busy,
                            families: Dictionary(uniqueKeysWithValues: taken.map { pid, cores in (pid, load?.families[pid].map { ($0 + cores) / 2 } ?? cores) }))
        load = next
        return next
    }
}

/// Watches the fast cores for as long as somebody asks it to look.
public actor CoreMeter {
    private var processor = ProcessorMeter()
    private var tally = CoreTally()

    public init() {}

    /// - Parameter heads: The apps to tell apart. What belongs to none of them is only in the sum.
    public func look(at heads: [Family.Head]) -> CoreLoad? {
        let families = Family.sort(ProcessTable.snapshot(), to: heads)
        let isMixed = processor.isEfficiency.contains(true), cores = processor.load()
        let times = FastTime.read(families.values.joined(), isMixed: isMixed), now = ProcessInfo.processInfo.systemUptime
        let fast = zip(cores, processor.isEfficiency).filter { !$0.1 }.map(\.0)
        return tally.add(times, families: families, busy: fast.reduce(0, +), of: fast.count, isMixed: isMixed, at: now)
    }
}

/// How long processes have been on the fast cores, by the kernel's own count.
public enum FastTime {
    /// Nanoseconds by process, for those the user may look at: the own ones.
    /// - Parameter isMixed: The Mac has cores of two kinds. Where all are alike the kernel does not
    ///   tell them apart, and the whole time counts.
    public static func read(_ pids: some Sequence<pid_t>, isMixed: Bool = true) -> [pid_t: UInt64] {
        var base = mach_timebase_info_data_t()
        guard mach_timebase_info(&base) == KERN_SUCCESS, base.denom > 0 else { return [:] }
        return pids.reduce(into: [:]) { times, pid in
            var info = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard status == 0 else { return }
            // The kernel counts in ticks of its own clock, which are not nanoseconds on Apple silicon.
            let ticks = isMixed ? info.ri_user_ptime + info.ri_system_ptime : info.ri_user_time + info.ri_system_time
            times[pid] = UInt64(Double(ticks) * Double(base.numer) / Double(base.denom))
        }
    }
}
