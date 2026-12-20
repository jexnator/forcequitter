import ForcequitterKit
import Foundation

/// What one measurement of the internet connection came back with.
public struct SpeedResult: Codable, Equatable, Sendable {
    public var date: Date
    /// Bits per second.
    public var down: Double
    public var up: Double
    /// Milliseconds for one round trip while the line is idle.
    public var latency: Double?
    /// Round trips per minute while the line is busy: how well it still answers under load.
    public var responsiveness: Double?
    /// Megabytes the measurement moved, in both directions together.
    public var megabytes: Double
    public var interface: String?

    public init(date: Date, down: Double, up: Double, latency: Double? = nil, responsiveness: Double? = nil, megabytes: Double = 0, interface: String? = nil) {
        self.date = date
        self.down = down
        self.up = up
        self.latency = latency
        self.responsiveness = responsiveness
        self.megabytes = megabytes
        self.interface = interface
    }

    /// Milliseconds a round trip takes while the line is busy.
    public var loadedLatency: Double? {
        responsiveness.flatMap { $0 > 0 ? 60_000 / $0 : nil }
    }
}

/// What a connection is good for, in the words of what people do with it.
public struct SpeedVerdict: Equatable, Sendable {
    public enum Grade: Sendable {
        case good, fair, poor
    }

    public let title: String
    public let detail: String
    public let grade: Grade

    /// Reads a result the way someone would who wants to know what it means for their evening.
    public static func verdicts(for result: SpeedResult) -> [SpeedVerdict] {
        let down = result.down / 1_000_000, up = result.up / 1_000_000
        var verdicts: [SpeedVerdict] = []
        // A stream in 4K takes about 25 megabits, in HD about 8.
        let streams = Int(down / 25)
        verdicts.append(streams >= 1
            ? SpeedVerdict(title: "4K streaming", detail: streams == 1 ? "One stream, with little to spare" : "\(min(streams, 99)) streams at once", grade: streams >= 2 ? .good : .fair)
            : SpeedVerdict(title: "4K streaming", detail: down >= 8 ? "HD yes, 4K will buffer" : "Will buffer", grade: down >= 8 ? .fair : .poor))
        // A call needs little speed, but it needs the line to keep answering while others use it.
        let loaded = result.loadedLatency
        let callGrade: Grade = up < 1.5 || down < 1.5 ? .poor : (loaded ?? 0) > 400 ? .poor : up < 4 || (loaded ?? 0) > 150 ? .fair : .good
        let callDetail: String = switch callGrade {
        case .good: "Clear, also while something else loads"
        case .fair: (loaded ?? 0) > 150 ? "Fine alone, choppy while something loads" : "Works, with little upload to spare"
        case .poor: up < 1.5 ? "Too little upload" : "Stutters as soon as something loads"
        }
        verdicts.append(SpeedVerdict(title: "Video calls", detail: callDetail, grade: callGrade))
        if let latency = result.latency {
            let grade: Grade = latency <= 40 ? .good : latency <= 90 ? .fair : .poor
            verdicts.append(SpeedVerdict(title: "Games and remote desktops", detail: grade == .good ? "Feels direct" : grade == .fair ? "Playable, with a slight delay" : "Feels slow to react", grade: grade))
        }
        verdicts.append(SpeedVerdict(title: "Sending 1 GB", detail: up > 0 ? "About \(duration(8000 / up))" : "Not possible", grade: up >= 20 ? .good : up >= 5 ? .fair : .poor))
        verdicts.append(SpeedVerdict(title: "Loading 10 GB", detail: down > 0 ? "About \(duration(80_000 / down))" : "Not possible", grade: down >= 100 ? .good : down >= 25 ? .fair : .poor))
        return verdicts
    }

    /// A length of time the way it is said: "40 s", "4 min", "1 h 20 min".
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "forever" }
        if seconds < 90 { return "\(max(Int(seconds.rounded()), 1)) s" }
        let minutes = Int((seconds / 60).rounded())
        return minutes < 90 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

/// Measures the connection with the tool macOS ships for it. It talks to Apple's own measuring
/// servers, the ones every Mac and iPhone uses, so no third party is involved and nothing has to
/// be kept up to date.
public enum SpeedTest {
    static let tool = "/usr/bin/networkQuality"

    public static var isAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: tool)
    }

    /// Reads what the tool reports. Nil for anything that is not a complete measurement.
    static func parse(_ report: Data, at date: Date) -> SpeedResult? {
        guard let fields = try? JSONSerialization.jsonObject(with: report) as? [String: Any],
              let down = fields["dl_throughput"] as? Double, let up = fields["ul_throughput"] as? Double, down >= 0, up >= 0, down.isFinite, up.isFinite else { return nil }
        let moved = ((fields["dl_bytes_transferred"] as? Double) ?? 0) + ((fields["ul_bytes_transferred"] as? Double) ?? 0)
        func positive(_ key: String) -> Double? { (fields[key] as? Double).flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
        return SpeedResult(date: date, down: down, up: up, latency: positive("base_rtt"), responsiveness: positive("responsiveness"),
                           megabytes: moved / 1_000_000, interface: (fields["interface_name"] as? String).map { String($0.prefix(16)) })
    }

    /// A running measurement, which can be called off.
    public final class Run: @unchecked Sendable {
        private let process = Process()

        public func cancel() {
            if process.isRunning { process.terminate() }
        }

        /// Starts the tool and waits for it. Nil if it failed or was called off.
        /// - Parameter seconds: The longest the measurement may take.
        public func result(within seconds: Int = 20) async -> SpeedResult? {
            await withCheckedContinuation { continuation in
                let output = Pipe()
                process.executableURL = URL(fileURLWithPath: SpeedTest.tool)
                // One direction after the other, so that each can be watched; computer-readable.
                process.arguments = ["-c", "-s", "-M", String(min(max(seconds, 6), 60))]
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                process.terminationHandler = { process in
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    continuation.resume(returning: process.terminationStatus == 0 ? SpeedTest.parse(data, at: Date()) : nil)
                }
                do { try process.run() } catch { continuation.resume(returning: nil) }
            }
        }

        public init() {}
    }
}

/// The measurements that were taken, to see how today compares.
public struct SpeedHistory: Codable, Equatable, Sendable {
    public private(set) var results: [SpeedResult] = []

    public init() {}

    public mutating func add(_ result: SpeedResult) {
        results.append(result)
        // A few months of measuring now and then; more would only be a longer file.
        if results.count > 60 { results.removeFirst(results.count - 60) }
    }

    /// What this connection usually delivers: the middle of the earlier measurements.
    public func usual(before result: SpeedResult) -> Double? {
        let earlier = results.filter { $0.date < result.date }.map(\.down).sorted()
        return earlier.count >= 2 ? earlier[earlier.count / 2] : nil
    }
}
