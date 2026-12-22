import Darwin
import Foundation
import ProcessesCore

/// A program, and how much of something it takes: cores, bytes, bytes per second.
public struct Taker: Equatable, Sendable {
    /// Root of the bundle or the executable.
    public let path: String
    public let name: String
    public let amount: Double

    public init(path: String, name: String, amount: Double) {
        self.path = path
        self.name = name
        self.amount = amount
    }
}

/// The programs behind the readings, whoever takes most first. Empty where nobody stands out.
public struct Takers: Equatable, Sendable {
    /// In processor cores.
    public var processor: [Taker] = []
    /// In shares of the graphics processor's time.
    public var graphics: [Taker] = []
    /// In bytes.
    public var memory: [Taker] = []
    /// In bytes per second, both directions together.
    public var network: [Taker] = []

    public init() {}
}

/// Something of a process that is counted: one of its connections, or one of its queues at the
/// graphics processor.
struct Counter: Hashable, Sendable {
    let pid: pid_t
    let name: String
}

/// Turns what was counted so far into what each process uses per second.
struct RateMeter: Sendable {
    private var last: (totals: [Counter: UInt64], at: TimeInterval)?

    /// The rates since the look before; none at the first one. What came and went in between is
    /// missed: this answers who, and leaves how much to the counters of the Mac as a whole.
    mutating func rates(of totals: [Counter: UInt64], at now: TimeInterval) -> [pid_t: Double] {
        let before = last.flatMap { now > $0.at ? $0 : nil }
        last = (totals, now)
        guard let before else { return [:] }
        return totals.reduce(into: [:]) { rates, entry in
            // A count that went down belongs to something new under an old name.
            let old = before.totals[entry.key] ?? 0
            if entry.value > old { rates[entry.key.pid, default: 0] += Double(entry.value - old) / (now - before.at) }
        }
    }
}

/// Finds out who takes most of the Mac. Loads and rates cover the time since the look before, so
/// the first look names nobody but who holds the memory.
public actor TakerMeter {
    private var loads = LoadMeter()
    private var traffic = RateMeter()
    private var graphics = RateMeter()
    private var last: TimeInterval = 0

    public init() {}

    /// - Parameter others: Reads what the processes of other users have used, given the user it
    ///   does not have to look at.
    public func takers(others: @Sendable (uid_t) -> [pid_t: Usage] = { Usage.overheard(by: $0) }) -> Takers {
        let look = Look.take(others: others)
        if look.at - last > Telemetry.memory { (loads, traffic, graphics) = (LoadMeter(), RateMeter(), RateMeter()) }
        last = look.at
        // Several sockets may bear the same name, as those that wait for everybody do.
        let connections = Dictionary(Socket.connections().map { (Counter(pid: $0.pid, name: $0.name), $0.bytes) }, uniquingKeysWith: +)
        return Self.takers(of: look.programs, loads: loads.loads(of: look.programs, from: look.usages, at: look.at),
                           traffic: traffic.rates(of: connections, at: look.at), graphics: graphics.rates(of: GraphicsMeter.clients(), at: look.at))
    }

    /// The first two of each kind, if they take enough to be worth a name.
    /// - Parameters:
    ///   - traffic: Bytes per second and process.
    ///   - graphics: Nanoseconds of the graphics processor per second and process.
    static func takers(of programs: [Program], loads: [Program.ID: Load], traffic: [pid_t: Double], graphics: [pid_t: Double]) -> Takers {
        func most(_ least: Double, _ amount: (Program) -> Double?) -> [Taker] {
            let all = programs.compactMap { program in amount(program).flatMap { $0 >= least ? Taker(path: program.id, name: program.name, amount: $0) : nil } }
            return Array(all.sorted { ($1.amount, $0.name) < ($0.amount, $1.name) }.prefix(2))
        }
        func sum(_ rates: [pid_t: Double]) -> (Program) -> Double? {
            { program in program.processes.reduce(0) { $0 + (rates[$1.pid] ?? 0) } }
        }
        var takers = Takers()
        takers.processor = most(0.1) { loads[$0.id]?.cores }
        takers.graphics = most(0.02, sum(graphics.mapValues { $0 / 1e9 }))
        takers.memory = most(104_857_600) { loads[$0.id]?.memory.map { Double($0) } }
        takers.network = most(10_240, sum(traffic))
        return takers
    }
}
