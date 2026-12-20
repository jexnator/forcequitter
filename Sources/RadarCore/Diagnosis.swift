import Foundation

/// One thing a measurement says about the connection, in a sentence, with how good that is.
public struct Finding: Equatable, Sendable {
    public let title: String
    public let detail: String
    public let grade: SpeedVerdict.Grade

    public init(title: String, detail: String, grade: SpeedVerdict.Grade) {
        self.title = title
        self.detail = detail
        self.grade = grade
    }
}

/// Reads a measurement for what a speed alone does not say: which stretch of the way sets the
/// limit, whether the line keeps answering while it is busy, and how evenly it delivers.
public enum Diagnosis {
    /// How well a line keeps answering while it is busy, as a school grade: by how many
    /// milliseconds a round trip grows under load.
    public static func grade(forDelay milliseconds: Double) -> String {
        switch milliseconds {
        case ..<5: "A+"
        case ..<30: "A"
        case ..<60: "B"
        case ..<200: "C"
        case ..<400: "D"
        default: "F"
        }
    }

    public static func findings(for result: SpeedResult) -> [Finding] {
        var findings: [Finding] = []
        let megabits = result.down / 1_000_000
        if let link = result.link, let rate = link.rate, rate > 0 {
            let linkMegabits = rate / 1_000_000
            if link.isWireless {
                // Of the rate a Wi-Fi link runs at, a good half gets through as data.
                let usable = linkMegabits * 0.6
                let signal = [link.signalWord.map { "\($0) signal" }, link.signal.map { "\($0) dBm" }].compactMap { $0 }.joined(separator: ", ")
                let where_ = [link.standard, link.band, link.channel.map { "channel \($0)" }].compactMap { $0 }.joined(separator: " · ")
                if (link.signal ?? 0) < -75 {
                    findings.append(Finding(title: "The Wi-Fi signal is weak", detail: "\(signal). Nearer to the router it carries more.", grade: .poor))
                } else if megabits >= usable * 0.8 {
                    findings.append(Finding(title: "The Wi-Fi is the limit", detail: "The link runs at \(number(linkMegabits)) Mbit/s, of which about \(number(usable)) get through. \(where_).", grade: .fair))
                } else {
                    findings.append(Finding(title: "The line is the limit, not the Wi-Fi", detail: "The Wi-Fi link runs at \(number(linkMegabits)) Mbit/s, \(signal.isEmpty ? where_ : signal).", grade: .good))
                }
            } else if megabits >= linkMegabits * 0.9 {
                findings.append(Finding(title: "The cable link is the limit", detail: "It runs at \(number(linkMegabits)) Mbit/s. A newer cable or port would let more through.", grade: .fair))
            } else {
                findings.append(Finding(title: "The line is the limit, not the cable", detail: "The cable link runs at \(number(linkMegabits)) Mbit/s.", grade: .good))
            }
        }
        if let idle = result.idleLatency, let loaded = result.loadedLatency {
            let delay = max(loaded - idle, 0), mark = grade(forDelay: delay)
            // Which way is the slow one, if one of them clearly is.
            let down = result.underDownload?.median, up = result.underUpload?.median
            let slower = down.flatMap { down in up.flatMap { up in up > down * 1.5 ? " Sending is what slows it." : down > up * 1.5 ? " Loading is what slows it." : nil } } ?? ""
            let figures = "\(Int(idle.rounded())) ms idle, \(Int(loaded.rounded())) ms while busy."
            switch delay {
            case ..<30: findings.append(Finding(title: "Stays quick while busy · \(mark)", detail: figures + " A call does not notice a download.", grade: .good))
            case ..<200: findings.append(Finding(title: "Slows down while busy · \(mark)", detail: figures + slower, grade: .fair))
            default: findings.append(Finding(title: "Stalls while busy · \(mark)", detail: figures + slower + " Calls and games stutter as soon as something loads.", grade: .poor))
            }
        }
        if let router = result.router, router.asked > 0 {
            if router.lost * 10 >= router.asked {
                findings.append(Finding(title: "The way to the router loses packets", detail: "\(router.lost) of \(router.asked) questions stayed unanswered. That is the Wi-Fi or the cable, not the line.", grade: .poor))
            } else if let idle = router.idle {
                let busy = router.loaded.map { ", \(time($0.median)) while busy" } ?? ""
                findings.append(idle.median > 15
                    ? Finding(title: "The way to the router is slow", detail: "\(time(idle.median)) for a few metres\(busy). A crowded channel or a weak signal.", grade: .fair)
                    : Finding(title: "The router answers at once", detail: "\(time(idle.median)) idle\(busy)\(router.lost > 0 ? ", \(router.lost) of \(router.asked) lost" : ", none lost").", grade: .good))
            }
        }
        if let unevenness = result.trace?.unevenness {
            findings.append(unevenness < 0.15
                ? Finding(title: "Delivers evenly", detail: "The speed held steady for the whole measurement.", grade: .good)
                : unevenness < 0.4
                ? Finding(title: "Delivers in waves", detail: "The speed moved by about \(Int((unevenness * 100).rounded())) % around its middle.", grade: .fair)
                : Finding(title: "Delivers unevenly", detail: "The speed swung by about \(Int((unevenness * 100).rounded())) %. A shared or a mobile line does that.", grade: .poor))
        }
        return findings
    }

    /// Megabits the way they are said: one decimal below ten, none above.
    static func number(_ megabits: Double) -> String {
        megabits < 10 ? String(format: "%.1f", megabits) : String(Int(megabits.rounded()))
    }

    public static func time(_ milliseconds: Double) -> String {
        milliseconds < 10 ? String(format: "%.1f ms", milliseconds) : "\(Int(milliseconds.rounded())) ms"
    }
}
