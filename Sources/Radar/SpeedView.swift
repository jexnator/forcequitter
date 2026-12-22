import DesignKit
import RadarCore
import SwiftUI

/// Where a speed stands on the dial. Every tenfold takes the same stretch of it, so that a line
/// of five megabits and one of five hundred are both read off the middle of the dial and not
/// off one of its ends.
enum SpeedScale {
    /// The speeds that have a mark, in megabits per second.
    static let marks: [Double] = [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10_000]

    /// The top of the dial: a thousand megabits, or ten thousand for the few lines beyond that.
    static func top(for megabits: Double) -> Double {
        megabits > 900 ? 10_000 : 1000
    }

    /// Between 0 and 1. Below one megabit the dial runs straight, in the little room before its first mark.
    static func share(of megabits: Double, top: Double) -> Double {
        guard megabits > 1 else { return max(megabits, 0) * 0.04 }
        return min(0.04 + 0.96 * log10(megabits) / log10(top), 1)
    }

    static func label(_ megabits: Double) -> String {
        megabits >= 1000 ? "\(Int(megabits / 1000))G" : "\(Int(megabits))"
    }
}

/// The speed of the connection: an instrument while it is measured, and afterwards what the
/// measurement says about the line, the Wi-Fi and what both are good for.
struct SpeedView: View {
    let model: RadarModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                instrument
                // From what it means to what it is made of.
                if let speed = model.speed, !model.isMeasuring {
                    goodFor(speed)
                    closer(speed)
                    delay(speed)
                    earlier(speed)
                    footer(speed)
                } else if !model.isMeasuring {
                    caption("Moves 100 to 400 MB, to and from Apple's own measuring servers.")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    // MARK: The instrument

    /// What the dial shows: the measurement that runs, or else the last one.
    private var shown: (down: Double, up: Double, trace: SpeedTrace?, isSending: Bool?) {
        if case .measuring(let down, let up) = model.phase { return (down, up, SpeedTrace(down: model.live.down, up: model.live.up), model.live.isSending) }
        return (model.speed?.down ?? 0, model.speed?.up ?? 0, model.speed?.trace, nil)
    }

    private var instrument: some View {
        let shown = shown, isLive = model.isMeasuring, isEmpty = !isLive && model.speed == nil
        let peak = (down: shown.trace?.down.max() ?? shown.down, up: shown.trace?.up.max() ?? shown.up)
        let top = SpeedScale.top(for: max(peak.down, peak.up, model.speed?.down ?? 0, model.usual ?? 0) / 1_000_000)
        // While it runs the large figure is the way that is being measured; afterwards the way down.
        let isSending = isLive && shown.isSending == true
        return Card {
            VStack(spacing: 6) {
                ZStack {
                    DialFace(top: top)
                    DialArc(share: 1).stroke(Theme.control, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    DialArc(share: SpeedScale.share(of: shown.down / 1_000_000, top: top)).stroke(Theme.signal, style: StrokeStyle(lineWidth: 10, lineCap: .round)).opacity(isEmpty ? 0 : 1)
                    DialArc(share: 1).stroke(Theme.control, style: StrokeStyle(lineWidth: 5, lineCap: .round)).padding(17)
                    DialArc(share: SpeedScale.share(of: shown.up / 1_000_000, top: top)).stroke(Theme.accent.opacity(isEmpty ? 0 : 0.8), style: StrokeStyle(lineWidth: 5, lineCap: .round)).padding(17)
                    if isLive { DialPeaks(top: top, down: peak.down / 1_000_000, up: peak.up / 1_000_000) }
                    // Nothing measured is not a speed of zero.
                    if isEmpty || isLive && shown.isSending == nil {
                        DialCenter { Text(isEmpty ? "Mbit/s" : "Finding a server").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.tertiary) }
                    } else {
                        DialFigure(isUp: isSending, isLive: isLive, value: isSending ? shown.up : shown.down, other: isSending ? shown.down : shown.up)
                    }
                }
                .frame(height: 190)
                .padding(.top, 10)
                .animation(.easeOut(duration: 0.25), value: shown.down)
                .animation(.easeOut(duration: 0.25), value: shown.up)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(isEmpty ? "Not measured yet" : "\(Speed.number(shown.down)) megabits per second down, \(Speed.number(shown.up)) up")
                if let trace = shown.trace, trace.down.count > 1 {
                    RunChart(trace: trace, isLive: isLive)
                        .frame(height: 46)
                        .padding(.horizontal, 2)
                }
            }
        }
    }

    // MARK: What was measured

    /// What the line does for someone's evening. It comes first, because it is what the figures
    /// are measured for.
    private func goodFor(_ speed: SpeedResult) -> some View {
        titled("Good for") {
            ForEach(SpeedVerdict.verdicts(for: speed), id: \.title) { verdict in
                HStack(spacing: 8) {
                    mark(verdict.grade)
                    Text(verdict.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(verdict.detail).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// What the measurement says beyond its two figures, a sentence each.
    @ViewBuilder private func closer(_ speed: SpeedResult) -> some View {
        let findings = Diagnosis.findings(for: speed)
        if !findings.isEmpty {
            titled("Looked at closer") {
                ForEach(findings, id: \.title) { finding in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        mark(finding.grade)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(finding.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.primary)
                            Text(finding.detail.holdingUnits).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    /// How long an answer takes, from the nearest to the one a busy line gives: what a call feels.
    @ViewBuilder private func delay(_ speed: SpeedResult) -> some View {
        let measured: [(title: String, time: Double?)] = [("To the router", speed.router?.idle?.median), ("To the internet", speed.idleLatency),
                                                          ("While loading", speed.underDownload?.median), ("While sending", speed.underUpload?.median)]
        let rows = measured.compactMap { row in row.time.map { (title: row.title, time: $0) } }, longest = rows.map(\.time).max() ?? 0
        if longest > 0 {
            titled("Delay") {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                    ForEach(rows, id: \.title) { row in
                        GridRow {
                            Text(row.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.primary)
                            Meter(row.time / longest)
                            Text(Diagnosis.time(row.time)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondary).gridColumnAlignment(.trailing)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                caption("For a question and its answer\(speed.idle.map { ", ±\(Diagnosis.time($0.jitter)) from one to the next" } ?? "").")
            }
        }
    }

    /// The measurements so far as bars, this one in colour, with what the line usually delivers.
    @ViewBuilder private func earlier(_ speed: SpeedResult) -> some View {
        let results = model.history.results.suffix(30), count = "\(model.history.results.count) measurements"
        if results.count > 1 {
            let top = max(results.map(\.down).max() ?? 1, 1)
            Readout(title: model.usual == nil ? "Earlier" : "Usually", value: model.usual.map { "\(Speed.number($0)) down" } ?? count) {
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(results.enumerated()), id: \.offset) { _, result in
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(result.date == speed.date ? Theme.signal : Theme.primary.opacity(0.16))
                            .frame(maxWidth: 9)
                            .frame(height: max(26 * result.down / top, 2))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .bottomLeading)
                caption([model.usual == nil ? nil : count, model.history.best.map { "best \(Speed.number($0)) Mbit/s down" }].compactMap { $0 }.joined(separator: " · "))
            }
        }
    }

    /// Against whom, over what, and what it cost.
    private func footer(_ speed: SpeedResult) -> some View {
        let server = speed.place.map { "Against Apple in \($0)" } ?? "Against Apple's measuring servers"
        let over = speed.link.map { link in
            link.isWireless ? [link.standard ?? "Wi-Fi", link.band, link.width.map { "\($0) MHz" }].compactMap { $0 }.joined(separator: ", ") : "cable"
        }
        return caption([server, over.map { "over \($0)" }, "moved \(Int(speed.megabytes.rounded())) MB", Age.text(speed.date, now: Date())].compactMap { $0 }.joined(separator: " · "), lines: 2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 8)
    }

    /// Good, so-so or bad as a sign, so that no colour has to be learned.
    private func mark(_ grade: SpeedVerdict.Grade) -> some View {
        let (sign, tint) = switch grade {
        case .good: ("checkmark", Theme.accent)
        case .fair: ("minus", Theme.tertiary)
        case .poor: ("xmark", Theme.primary)
        }
        return Text(Image(systemName: sign)).font(.system(size: 9, weight: .bold)).foregroundStyle(tint).frame(width: 12)
            .accessibilityLabel(grade == .good ? "Good" : grade == .fair ? "Fair" : "Poor")
    }

    private func titled(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.tertiary).accessibilityAddTraits(.isHeader)
                content()
            }
        }
    }

    private func caption(_ text: String, lines: Int = 1) -> some View {
        Text(text.holdingUnits).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(lines)
    }
}

/// Three quarters of a circle, open at the bottom, filled from the left to a share.
private struct DialArc: Shape {
    var share: Double

    var animatableData: Double {
        get { share }
        set { share = newValue }
    }

    /// The middle of the dial and how far its outer arc lies from it.
    static func frame(in rect: CGRect) -> (center: CGPoint, radius: CGFloat) {
        let radius = min(rect.width / 2, rect.height * 0.62) - 18
        return (CGPoint(x: rect.midX, y: rect.minY + radius + 18), radius)
    }

    /// The angle at a share of the way round, in degrees: from lower left over the top to lower right.
    static func angle(at share: Double) -> Double {
        150 + 240 * min(max(share, 0), 1)
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let frame = Self.frame(in: rect)
        path.addArc(center: frame.center, radius: frame.radius, startAngle: .degrees(Self.angle(at: 0)), endAngle: .degrees(Self.angle(at: max(share, 0.001))), clockwise: false)
        return path
    }
}

/// Puts something exactly into the middle of the dial, which is not the middle of its frame:
/// the circle is open at the bottom.
private struct DialCenter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { box in
            let center = DialArc.frame(in: CGRect(origin: .zero, size: box.size)).center
            content.fixedSize().position(center)
        }
    }
}

/// The large figure in the very middle of the dial, both ways. What belongs to it stands above
/// and below it on the same axis: a sign at its side would push it off the middle, or make it
/// look as if it were.
private struct DialFigure: View {
    let isUp: Bool
    let isLive: Bool
    /// Megabits per second: the way the large figure is about, and the other one.
    let value: Double
    let other: Double

    private static let font: NSFont = {
        let plain = NSFont.systemFont(ofSize: 46, weight: .light)
        return plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: plain.pointSize) } ?? plain
    }()

    var body: some View {
        DialCenter {
            Color.clear.frame(width: 150, height: 120)
                .overlay { figure }
                .overlay { arrow(isUp, 15, .semibold).offset(y: -34) }
                .overlay { rest.fixedSize().alignmentGuide(VerticalAlignment.center) { $0[.top] - 25 } }
        }
    }

    /// Centred by its ink, not by its box: a figure that ends in a one has empty room behind it,
    /// which the eye does not count. While it counts, digits of one width hold still instead.
    private var figure: some View {
        let text = Speed.number(value), middle = isLive ? nil : Self.ink(of: text).midX, rise = Self.font.capHeight / 2
        return Text(text).font(isLive ? Font(Self.font).monospacedDigit() : Font(Self.font)).foregroundStyle(Theme.primary).contentTransition(.numericText())
            .fixedSize()
            .alignmentGuide(HorizontalAlignment.center) { box in middle.map { box[.leading] + $0 } ?? box.width / 2 }
            .alignmentGuide(VerticalAlignment.center) { $0[.firstTextBaseline] - rise }
    }

    /// The part of a line that is drawn, counted from where the line begins.
    private static func ink(of text: String) -> CGRect {
        CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])), .useGlyphPathBounds)
    }

    private var rest: some View {
        VStack(spacing: 6) {
            Text(isLive ? "Mbit/s, \(isUp ? "sending" : "loading")" : "Mbit/s \(isUp ? "up" : "down")").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiary)
            HStack(spacing: 4) {
                arrow(!isUp, 9.5, .bold)
                Text("\(Speed.number(other)) \(isUp ? "down" : "up")").font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func arrow(_ isUp: Bool, _ size: CGFloat, _ weight: Font.Weight) -> some View {
        Image(systemName: isUp ? "arrow.up" : "arrow.down").font(.system(size: size, weight: weight)).foregroundStyle(isUp ? Theme.accent : Theme.signal)
    }
}

/// What does not move on the dial: a mark at every speed that has one, a figure at every tenfold.
private struct DialFace: View {
    let top: Double

    var body: some View {
        Canvas { context, size in
            let frame = DialArc.frame(in: CGRect(origin: .zero, size: size))
            func point(_ share: Double, _ radius: CGFloat) -> CGPoint {
                let angle = DialArc.angle(at: share) * .pi / 180
                return CGPoint(x: frame.center.x + cos(angle) * radius, y: frame.center.y + sin(angle) * radius)
            }
            for mark in SpeedScale.marks where mark <= top {
                let share = SpeedScale.share(of: mark, top: top), isTenfold = log10(mark) == log10(mark).rounded()
                var line = Path()
                line.move(to: point(share, frame.radius + 8))
                line.addLine(to: point(share, frame.radius + (isTenfold ? 14 : 11)))
                context.stroke(line, with: .color(Theme.primary.opacity(isTenfold ? 0.4 : 0.2)), lineWidth: 1)
                if isTenfold {
                    context.draw(Text(SpeedScale.label(mark)).font(.system(size: 9, weight: .medium)).foregroundColor(Theme.tertiary), at: point(share, frame.radius + 23), anchor: .center)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// How high each way got while it is measured: a bar across its arc, laid over it, that stays
/// where the arc reached its farthest while the arc itself follows the moment.
private struct DialPeaks: View {
    let top: Double
    /// Megabits per second.
    let down: Double
    let up: Double

    var body: some View {
        Canvas { context, size in
            let frame = DialArc.frame(in: CGRect(origin: .zero, size: size))
            func point(_ share: Double, _ radius: CGFloat) -> CGPoint {
                let angle = DialArc.angle(at: share) * .pi / 180
                return CGPoint(x: frame.center.x + cos(angle) * radius, y: frame.center.y + sin(angle) * radius)
            }
            // Each bar a little longer than its arc is wide, so that it reads as a mark on it.
            for (peak, radius, half) in [(down, frame.radius, CGFloat(7)), (up, frame.radius - 17, CGFloat(4.5))] where peak > 1 {
                let share = SpeedScale.share(of: peak, top: top)
                var line = Path()
                line.move(to: point(share, radius - half))
                line.addLine(to: point(share, radius + half))
                context.stroke(line, with: .color(Theme.primary.opacity(0.85)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The run itself: what went through the line from its first to its last moment, loading in
/// one colour and sending in the other.
private struct RunChart: View {
    let trace: SpeedTrace
    let isLive: Bool

    var body: some View {
        Canvas { context, size in
            // A run takes about four dozen looks; while it goes on, the room for the rest stays open.
            let count = max(trace.down.count, trace.up.count), slots = max(count, isLive ? 46 : 2)
            let top = max(trace.down.max() ?? 0, trace.up.max() ?? 0, 1)
            func x(_ index: Int) -> CGFloat { size.width * CGFloat(index) / CGFloat(slots - 1) }
            // Each way only where it carried something: along the ground both would lie on each other.
            func busy(_ values: [Double]) -> ClosedRange<Int>? {
                guard let first = values.firstIndex(where: { $0 > top / 100 }), let last = values.lastIndex(where: { $0 > top / 100 }) else { return nil }
                return max(first - 1, 0)...min(last + 1, values.count - 1)
            }
            func curve(_ values: [Double]) -> Path {
                var path = Path()
                guard let busy = busy(values) else { return path }
                path.addLines(busy.map { CGPoint(x: x($0), y: size.height - 2 - (size.height - 4) * CGFloat(values[$0] / top)) })
                return path
            }
            func area(_ values: [Double]) -> Path {
                var path = curve(values)
                guard let busy = busy(values) else { return path }
                path.addLine(to: CGPoint(x: x(busy.upperBound), y: size.height))
                path.addLine(to: CGPoint(x: x(busy.lowerBound), y: size.height))
                path.closeSubpath()
                return path
            }
            context.fill(area(trace.down), with: .linearGradient(Gradient(colors: [Theme.signal.opacity(0.42), Theme.signal.opacity(0.04)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(curve(trace.down), with: .color(Theme.signal), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            context.stroke(curve(trace.up), with: .color(Theme.accent.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            context.stroke(Path(CGRect(x: 0, y: size.height - 0.5, width: size.width, height: 0.5)), with: .color(Theme.hairline), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}
