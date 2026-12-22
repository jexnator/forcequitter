import Darwin
import ForcequitterKit
import Foundation

/// What a process has used since it started.
public struct Usage: Codable, Equatable, Sendable {
    /// Processor time in nanoseconds, all threads together.
    public let time: UInt64
    /// Memory in bytes, by the figure Activity Monitor shows. Nil if only the time is known.
    public let memory: UInt64?

    public init(time: UInt64, memory: UInt64?) {
        self.time = time
        self.memory = memory
    }

    /// Reads those of the processes the caller may read: a user the own ones, root every one.
    public static func read(_ pids: some Sequence<pid_t>) -> [pid_t: Usage] {
        var base = mach_timebase_info_data_t()
        guard mach_timebase_info(&base) == KERN_SUCCESS, base.denom > 0 else { return [:] }
        return pids.reduce(into: [:]) { usages, pid in
            var info = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard status == 0 else { return }
            // The kernel counts in ticks of its own clock, which are not nanoseconds on Apple silicon.
            let ticks = Double(info.ri_user_time) + Double(info.ri_system_time)
            usages[pid] = Usage(time: UInt64(ticks * Double(base.numer) / Double(base.denom)), memory: info.ri_phys_footprint)
        }
    }
}

extension Usage {
    /// What processes the caller may not read itself have used, by the word of `ps`, which macOS
    /// lets look at all of them. Processor time only: memory it counts in another way.
    /// - Parameter reader: Whose processes are left out.
    public static func overheard(by reader: uid_t) -> [pid_t: Usage] {
        parse(Tool.run("/bin/ps", ["-axo", "pid=,uid=,time="]) ?? "", without: reader)
    }

    /// Reads lines of a process id, a user id and a time in minutes, seconds and hundredths:
    /// "  342     0   1:55.87". There is one for every process of the Mac, so by the byte.
    static func parse(_ report: String, without reader: uid_t) -> [pid_t: Usage] {
        var report = report
        return report.withUTF8 { bytes in
            bytes.split(separator: UInt8(ascii: "\n")).reduce(into: [:]) { usages, line in
                // The hundredths follow a comma where the language of the Mac asks for one.
                let numbers = line.split { " :.,".utf8.contains($0) }.compactMap { UInt64(String(decoding: $0, as: UTF8.self)) }
                guard numbers.count == 5, let pid = pid_t(exactly: numbers[0]), numbers[1] != UInt64(reader) else { return }
                usages[pid] = Usage(time: ((numbers[2] * 60 + numbers[3]) * 100 + numbers[4]) * 10_000_000, memory: nil)
            }
        }
    }
}

/// What the app asks the root helper for because it may not read it itself: what the processes
/// of other users use. It changes nothing, and all it takes is a user id.
public struct UsageCall: HelperCall {
    public typealias Reply = [pid_t: Usage]
    public static let namespace = "usage"

    /// Whose processes the caller reads itself.
    public let reader: uid_t

    public init(reader: uid_t) {
        self.reader = reader
    }

    /// Carries the call out. Runs inside the helper, as root.
    public func perform() -> Reply {
        Usage.read(ProcessTable.snapshot().lazy.filter { $0.uid != reader }.map(\.pid))
    }
}

/// What a program takes of the Mac right now.
public struct Load: Equatable, Sendable {
    /// In processor cores: 1.5 is one and a half of them. Nil until it was looked at twice.
    public let cores: Double?
    /// In bytes. Nil if it may not be read.
    public let memory: UInt64?

    public init(cores: Double?, memory: UInt64?) {
        self.cores = cores
        self.memory = memory
    }

    /// The part of a core it takes, "38 %", counted the way Activity Monitor does. Nil for less
    /// than one percent, which is no news.
    public var effort: String? {
        cores.map { Int(($0 * 100).rounded()) }.flatMap { $0 > 0 ? "\($0) %" : nil }
    }

    /// The memory it takes: "340 MB", "1.2 GB".
    public var weight: String? {
        guard let memory else { return nil }
        let megabytes = Double(memory) / 1_048_576
        return megabytes < 1000 ? "\(max(Int(megabytes.rounded()), 1)) MB" : String(format: "%.1f GB", megabytes / 1024)
    }
}

/// Turns what processes have used so far into what their programs take right now.
public struct LoadMeter: Sendable {
    /// Seconds after which a look says nothing about now any more. So long nobody looked, and what
    /// came in between is not to be averaged into it.
    static let memory: TimeInterval = 20

    private var last: (usages: [pid_t: Usage], at: TimeInterval)?
    private var cores: [Program.ID: Double] = [:]

    public init() {}

    /// The loads since the look before, evened out with it so that the figures do not flicker.
    /// A program none of whose processes could be read has none.
    /// - Parameter now: Seconds on a clock that never jumps.
    public mutating func loads(of programs: [Program], from usages: [pid_t: Usage], at now: TimeInterval) -> [Program.ID: Load] {
        let before = last.flatMap { now > $0.at && now - $0.at <= Self.memory ? $0 : nil }
        last = (usages, now)
        var fresh: [Program.ID: Double] = [:], loads: [Program.ID: Load] = [:]
        for program in programs {
            let known = program.processes.compactMap { process in usages[process.pid].map { (process.pid, $0) } }
            guard !known.isEmpty else { continue }
            // Counted is who was there at both looks. A time that went down belongs to a new
            // process under an old id.
            let times = known.compactMap { pid, usage in before?.usages[pid].flatMap { usage.time >= $0.time ? usage.time - $0.time : nil } }
            if let before, !times.isEmpty {
                let share = Double(times.reduce(0, +)) / 1e9 / (now - before.at)
                fresh[program.id] = cores[program.id].map { ($0 + share) / 2 } ?? share
            }
            let weights = known.compactMap(\.1.memory)
            loads[program.id] = Load(cores: fresh[program.id].map { ($0 * 100).rounded() / 100 }, memory: weights.isEmpty ? nil : Self.even(weights.reduce(0, +)))
        }
        cores = fresh
        return loads
    }

    /// In steps of ten megabytes: a figure that is read, not one that is watched.
    private static func even(_ memory: UInt64) -> UInt64 {
        let step: UInt64 = 10 << 20
        return memory < step ? memory : (memory + step / 2) / step * step
    }
}

/// Notes who was seen how many times in a row, so that nothing is said after a single look.
public struct Streak<ID: Hashable & Sendable>: Sendable {
    private var counts: [ID: Int] = [:]

    public init() {}

    /// - Returns: Who was seen now and at the look before.
    public mutating func note(_ seen: some Sequence<ID>) -> Set<ID> {
        counts = seen.reduce(into: [:]) { $0[$1] = (counts[$1] ?? 0) + 1 }
        return Set(counts.lazy.filter { $0.value > 1 }.map(\.key))
    }
}

/// A program and the processor time it takes.
public struct Worker: Equatable, Sendable {
    /// Root of the bundle or the executable.
    public let path: String
    public let name: String
    /// How many processor cores it keeps busy.
    public let cores: Double

    public init(path: String, name: String, cores: Double) {
        self.path = path
        self.name = name
        self.cores = cores
    }
}

/// Finds out who works hardest. What a program takes shows from the second look on.
public actor WorkMeter {
    private var meter = LoadMeter()

    public init() {}

    /// Nil at the first look, and while nobody takes enough to be worth a name.
    /// - Parameter others: Reads what the processes of other users have used, given the user it
    ///   does not have to look at.
    public func hardest(others: @Sendable (uid_t) -> [pid_t: Usage] = { Usage.overheard(by: $0) }) -> Worker? {
        let look = Look.take(others: others), loads = meter.loads(of: look.programs, from: look.usages, at: look.at)
        let workers = look.programs.compactMap { program in loads[program.id]?.cores.map { Worker(path: program.id, name: program.name, cores: $0) } }
        return workers.max { $0.cores < $1.cores }.flatMap { $0.cores >= 0.1 ? $0 : nil }
    }
}
