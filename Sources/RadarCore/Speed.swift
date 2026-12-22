import ForcequitterKit
import Foundation

/// How a set of round trips is spread: the middle one, how much they differ from one to the
/// next, and the slow end.
public struct Spread: Codable, Equatable, Sendable {
    /// Milliseconds.
    public var median: Double
    /// Mean difference between one round trip and the next: what makes a call sound choppy.
    public var jitter: Double
    /// Nineteen out of twenty round trips are quicker than this.
    public var worst: Double
    public var count: Int

    public init(median: Double, jitter: Double, worst: Double, count: Int) {
        self.median = median
        self.jitter = jitter
        self.worst = worst
        self.count = count
    }

    /// Nil for no round trips, or for values that are none.
    public init?(_ samples: [Double]) {
        let clean = samples.filter { $0.isFinite && $0 > 0 }
        guard !clean.isEmpty else { return nil }
        let sorted = clean.sorted()
        median = sorted[sorted.count / 2]
        worst = sorted[min(Int((Double(sorted.count) * 0.95).rounded(.down)), sorted.count - 1)]
        jitter = clean.count > 1 ? zip(clean.dropFirst(), clean).map { abs($0 - $1) }.reduce(0, +) / Double(clean.count - 1) : 0
        count = clean.count
    }
}

/// What the Mac says about its own link to the network: the first stretch of the way.
public struct LinkFacts: Codable, Equatable, Sendable {
    public var isWireless: Bool
    /// What the link itself runs at, in bits per second.
    public var rate: Double?
    /// Signal and noise in dBm; the nearer to zero, the stronger.
    public var signal: Int?
    public var noise: Int?
    public var channel: Int?
    /// "2.4 GHz", "5 GHz" or "6 GHz".
    public var band: String?
    /// Width of the channel in MHz.
    public var width: Int?
    /// "Wi-Fi 6", as it is sold.
    public var standard: String?

    public init(isWireless: Bool, rate: Double? = nil, signal: Int? = nil, noise: Int? = nil, channel: Int? = nil, band: String? = nil, width: Int? = nil,
                standard: String? = nil) {
        self.isWireless = isWireless
        self.rate = rate
        self.signal = signal
        self.noise = noise
        self.channel = channel
        self.band = band
        self.width = width
        self.standard = standard
    }

    /// The signal in a word.
    public var signalWord: String? {
        signal.map { $0 >= -55 ? "very strong" : $0 >= -67 ? "strong" : $0 >= -75 ? "fair" : "weak" }
    }
}

/// How the router answered while the connection was measured: the part of the way that is the
/// user's own.
public struct RouterProbe: Codable, Equatable, Sendable {
    /// While the line was idle, and while it was busy.
    public var idle: Spread?
    public var loaded: Spread?
    public var asked: Int
    public var lost: Int

    public init(idle: Spread? = nil, loaded: Spread? = nil, asked: Int = 0, lost: Int = 0) {
        self.idle = idle
        self.loaded = loaded
        self.asked = asked
        self.lost = lost
    }
}

/// What went through the line while it was measured, in bits per second, a few times a second.
public struct SpeedTrace: Codable, Equatable, Sendable {
    public var down: [Double]
    public var up: [Double]

    public init(down: [Double] = [], up: [Double] = []) {
        self.down = down
        self.up = up
    }

    /// How evenly the line delivered once it was up to speed: 0 is perfectly even. Nil if there
    /// is too little to tell.
    public var unevenness: Double? {
        // Only while it was loading: afterwards the way down is idle, which says nothing. And
        // not the first quarter of that, which is the line getting up to speed.
        let peak = down.max() ?? 0
        let loading = down.filter { $0 > peak * 0.3 }
        let steady = loading.dropFirst(loading.count / 4)
        guard peak > 0, steady.count >= 6 else { return nil }
        let mean = steady.reduce(0, +) / Double(steady.count)
        guard mean > 0 else { return nil }
        return sqrt(steady.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(steady.count)) / mean
    }
}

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
    /// Round trips while the line was idle, while it was loading and while it was sending.
    /// Missing in measurements taken before these were kept.
    public var idle: Spread?
    public var underDownload: Spread?
    public var underUpload: Spread?
    /// The server it was measured against.
    public var endpoint: String?
    public var link: LinkFacts?
    public var router: RouterProbe?
    public var trace: SpeedTrace?

    public init(date: Date, down: Double, up: Double, latency: Double? = nil, responsiveness: Double? = nil, megabytes: Double = 0, interface: String? = nil,
                idle: Spread? = nil, underDownload: Spread? = nil, underUpload: Spread? = nil, endpoint: String? = nil) {
        self.date = date
        self.down = down
        self.up = up
        self.latency = latency
        self.responsiveness = responsiveness
        self.megabytes = megabytes
        self.interface = interface
        self.idle = idle
        self.underDownload = underDownload
        self.underUpload = underUpload
        self.endpoint = endpoint
    }

    /// Milliseconds a round trip takes while the line is idle: the middle of what was measured,
    /// or the tool's own figure.
    public var idleLatency: Double? {
        idle?.median ?? latency
    }

    /// Milliseconds a round trip takes while the line is busy: the slower of loading and sending.
    public var loadedLatency: Double? {
        let measured = [underDownload?.median, underUpload?.median].compactMap { $0 }.max()
        return measured ?? responsiveness.flatMap { $0 > 0 ? 60_000 / $0 : nil }
    }

    /// Where the server stands, read from its name: "Frankfurt". Nil if the name does not say.
    public var place: String? {
        endpoint.flatMap(SpeedTest.place(of:))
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

    /// All of them in one sentence.
    public static func summary(of verdicts: [SpeedVerdict]) -> String {
        let poor = verdicts.filter { $0.grade == .poor }.count
        if poor > 0 { return poor < 3 ? "A line with weak spots." : "A slow line." }
        return verdicts.contains { $0.grade == .fair } ? "A good line." : "A fast line."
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
        func spread(_ key: String) -> Spread? { Spread(((fields[key] as? [Any]) ?? []).prefix(2000).compactMap { ($0 as? NSNumber)?.doubleValue }) }
        // One direction after the other, the tool says how the line answers in each; measured
        // together, it gives one figure. The slower one is what a call would feel.
        let responsiveness = positive("responsiveness") ?? [positive("dl_responsiveness"), positive("ul_responsiveness")].compactMap { $0 }.min()
        return SpeedResult(date: date, down: down, up: up, latency: positive("base_rtt"), responsiveness: responsiveness,
                           megabytes: moved / 1_000_000, interface: (fields["interface_name"] as? String).map { String($0.prefix(16)) },
                           idle: spread("il_h2_req_resp"), underDownload: spread("lud_foreign_dl_h2_req_resp"), underUpload: spread("lud_foreign_ul_h2_req_resp"),
                           endpoint: (fields["test_endpoint"] as? String).flatMap { name in
                               name.count <= 80 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") } ? name : nil
                           })
    }

    /// Cities Apple names its measuring servers after, by the three letters in the server's name.
    private static let cities: [String: String] = [
        "fra": "Frankfurt", "zrh": "Zurich", "ams": "Amsterdam", "lhr": "London", "lon": "London", "cdg": "Paris", "par": "Paris", "mxp": "Milan", "mil": "Milan",
        "vie": "Vienna", "muc": "Munich", "ber": "Berlin", "dus": "Düsseldorf", "ham": "Hamburg", "mad": "Madrid", "bcn": "Barcelona", "arn": "Stockholm", "sto": "Stockholm",
        "cph": "Copenhagen", "osl": "Oslo", "hel": "Helsinki", "dub": "Dublin", "waw": "Warsaw", "prg": "Prague", "bru": "Brussels", "lis": "Lisbon", "gva": "Geneva",
        "nyc": "New York", "jfk": "New York", "ewr": "New York", "lax": "Los Angeles", "sjc": "San Jose", "sfo": "San Francisco", "ord": "Chicago", "chi": "Chicago",
        "dfw": "Dallas", "mia": "Miami", "sea": "Seattle", "iad": "Washington", "was": "Washington", "atl": "Atlanta", "den": "Denver", "bos": "Boston", "yyz": "Toronto",
        "nrt": "Tokyo", "tyo": "Tokyo", "kix": "Osaka", "sin": "Singapore", "hkg": "Hong Kong", "syd": "Sydney", "mel": "Melbourne", "gru": "São Paulo", "sao": "São Paulo",
        "bom": "Mumbai", "del": "Delhi", "jnb": "Johannesburg", "dxb": "Dubai", "icn": "Seoul", "sel": "Seoul",
    ]

    /// Where a server stands, from a name such as "defra3-edge-bx-025.aaplimg.com": two letters
    /// for the country, three for the city. A city that is not on the list is named by its letters.
    static func place(of endpoint: String) -> String? {
        let letters = endpoint.lowercased().prefix { $0.isLetter }
        guard letters.count == 5, endpoint.dropFirst(5).first.map({ $0.isNumber || $0 == "-" }) == true else { return nil }
        let code = String(letters.suffix(3))
        return cities[code] ?? code.uppercased()
    }

    /// A running measurement, which can be called off.
    public final class Run: @unchecked Sendable {
        private let process = Process()

        public func cancel() {
            if process.isRunning { process.terminate() }
        }

        /// Starts the tool and waits for it. Nil if it failed or was called off.
        /// - Parameter seconds: The longest the measurement may take.
        public func result(within seconds: Int = 12) async -> SpeedResult? {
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
        // How the line ran second by second is only of interest for the latest few.
        for index in results.indices.dropLast(8) { results[index].trace = nil }
    }

    /// The best the line ever delivered, in bits per second.
    public var best: Double? {
        results.map(\.down).max()
    }

    /// What this connection usually delivers: the middle of the earlier measurements.
    public func usual(before result: SpeedResult) -> Double? {
        let earlier = results.filter { $0.date < result.date }.map(\.down).sorted()
        return earlier.count >= 2 ? earlier[earlier.count / 2] : nil
    }
}
