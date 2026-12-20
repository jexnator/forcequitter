import DesignKit
import ModuleKit
import RadarCore
import SwiftUI

/// Who else is on this network: every device that answers, what it most likely is, and which
/// ones were not there the last time.
public enum RadarModule {
    public static let manifest = ModuleManifest(
        id: "radar", title: "Radar", symbol: "dot.radiowaves.left.and.right",
        summary: "The devices on your network, and which ones are new"
    ) { RadarModel(context: $0) }
}

extension RadarModel: ForcequitterModule {
    public var headline: Headline {
        if let notice { return notice }
        if area == .speed { return speedHeadline }
        if isLooking, look == nil { return Headline(title: "Looking around.", detail: "Takes two or three seconds.") }
        switch look {
        case nil:
            return Headline(title: "Who is on this network?", detail: "One look tells.")
        case .offline:
            return Headline(title: "This Mac is on no network.", detail: "Nothing to look at.")
        case .blocked:
            return Headline(title: "macOS keeps the network to itself.", detail: "Allow it when macOS asks, or under Privacy & Security › Local Network.", isAlert: true,
                            offer: .init("Open settings") { [weak self] in self?.openSettings() })
        case .unread:
            return Headline(title: "macOS keeps the list to itself.", detail: "You allowed the network, yet the list of neighbours stays shut. With root access on, the helper reads it.",
                            isAlert: true)
        case .devices(let devices):
            let fresh = devices.count { $0.isNew }
            return Headline(title: devices.count == 1 ? "1 device on this network." : "\(devices.count) devices on this network.",
                            detail: fresh == 0 ? "None of them is new." : fresh == 1 ? "1 was not here the last time." : "\(fresh) were not here the last time.")
        }
    }

    private var speedHeadline: Headline {
        switch phase {
        case .measuring(let down, let up):
            return Headline(title: up > down ? "Measuring the way up." : "Measuring the way down.", detail: "Against Apple's own measuring servers.")
        case .failed:
            return Headline(title: "The measurement did not finish.", detail: "No connection to the internet, or it was called off.", isAlert: true)
        case .idle:
            guard let speed else {
                return Headline(title: "How fast is this line?", detail: canMeasure ? "A measurement takes about twenty seconds." : "This macOS has no tool to measure with.")
            }
            let down = speed.down / 1_000_000
            guard let usual, usual > 0 else { return Headline(title: "\(Speed.number(speed.down)) down, \(Speed.number(speed.up)) up.", detail: "Megabits per second, measured \(Speed.age(speed.date, now: Date())).") }
            let change = Int(((down * 1_000_000 - usual) / usual * 100).rounded())
            return Headline(title: "\(Speed.number(speed.down)) down, \(Speed.number(speed.up)) up.",
                            detail: abs(change) < 8 ? "About what this line usually delivers." : change > 0 ? "\(change) % above what it usually delivers." : "\(-change) % below what it usually delivers.")
        }
    }

    public var scopes: [Scope] {
        Area.allCases.filter { $0 != .speed || canMeasure }.map { Scope(id: $0.rawValue, title: $0.title) }
    }

    public var scope: Scope.ID {
        get { area.rawValue }
        set {
            area = Area(rawValue: newValue) ?? .devices
            if area != .speed, look == nil { scan() }
        }
    }

    public var isSearchable: Bool { area != .speed }

    public var query: String {
        get { search }
        set { search = newValue }
    }

    public var prompt: String { "Search devices" }

    public var actions: [Action] {
        if area == .speed {
            return [isMeasuring
                ? Action(id: "radar.stop", symbol: "stop.fill", label: "Call the measurement off", role: .primary) { [weak self] in self?.cancelMeasure() }
                : Action(id: "radar.measure", symbol: "play.fill", label: "Measure the connection", role: .primary, isEnabled: canMeasure) { [weak self] in self?.measure() }]
        }
        return [Action(id: "radar.look", symbol: "arrow.clockwise", label: "Look again", role: .primary, isEnabled: !isLooking) { [weak self] in self?.scan() }]
    }

    public var states: [ActiveState] {
        isMeasuring ? [ActiveState(id: "radar.speed", symbol: "speedometer", title: "Measuring") { [weak self] in self?.cancelMeasure() }] : []
    }

    public func view() -> AnyView {
        AnyView(RadarView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        var commands = [Command(id: "radar.look", title: "Look at the network", detail: "Who is on it", icon: .symbol("dot.radiowaves.left.and.right"), opensModule: true) { [weak self] in
            self?.area = .devices
            self?.scan()
        }]
        if canMeasure {
            commands.append(Command(id: "radar.speed", title: "Measure the internet speed", detail: "Down, up and how it answers under load", icon: .symbol("speedometer"), opensModule: true) { [weak self] in
                self?.area = .speed
                self?.measure()
            })
        }
        return commands
    }
}

/// Numbers of a measurement, the way they are said.
enum Speed {
    /// Megabits per second: one decimal below ten, none above.
    static func number(_ bits: Double) -> String {
        let megabits = bits / 1_000_000
        return megabits < 10 ? String(format: "%.1f", megabits) : String(Int(megabits.rounded()))
    }

    static func age(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        if minutes < 60 * 36 { return "\(minutes / 60) h ago" }
        return "\(minutes / 1440) days ago"
    }

    /// The top of the dial for a speed: the next round figure above it.
    static func ceiling(for bits: Double) -> Double {
        let megabits = bits / 1_000_000
        return ([10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10_000].first { megabits <= $0 * 0.92 } ?? 10_000) * 1_000_000
    }
}

struct RadarView: View {
    let model: RadarModel

    var body: some View {
        if model.area == .speed {
            SpeedView(model: model)
        } else {
            devices
        }
    }

    @ViewBuilder private var devices: some View {
        let devices = model.devices
        if devices.isEmpty {
            EmptyState(text)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(devices) { device in
                        ListRow(title: device.title, detail: detail(device), detailTint: device.isNew ? Theme.accent : Theme.tertiary) {
                            SymbolIcon(device.kind.symbol)
                        } trailing: {
                            if device.isNew { Tag("NEW") }
                        }
                        .contextMenu {
                            Button("Copy address") { model.copy(device.ip, as: "Address") }
                            Button("Copy hardware address") { model.copy(device.mac, as: "Hardware address") }
                        }
                        .help(device.announcement ?? device.kind.title)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
        }
    }

    private var text: String {
        if model.isLooking { return "Looking around." }
        if model.total > 0 { return "No match for “\(model.search)”." }
        switch model.look {
        case .blocked: return "Allow “Local Network” for Forcequitter, then look again."
        case .unread: return "Unlock root access at the top right, then look again."
        case .offline: return "No network, no neighbours."
        default: return "Nothing has answered yet."
        }
    }

    /// Devices says what it is. Details adds where it is and who built it.
    private func detail(_ device: Device) -> String {
        switch model.area {
        case .details:
            // The maker is not said twice where the title already is the maker.
            return [device.ip, device.mac, device.name == nil ? nil : device.vendor].compactMap { $0 }.joined(separator: " · ")
        default:
            return device.title == device.kind.title ? device.ip : device.kind.title
        }
    }
}

/// The dial, what the numbers mean, and how today compares.
private struct SpeedView: View {
    let model: RadarModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                dial
                if let speed = model.speed, !model.isMeasuring {
                    HStack(spacing: 8) {
                        Readout(title: "Latency", value: speed.latency.map { "\(Int($0.rounded())) ms" } ?? "–") { caption("One round trip, line idle") }
                        Readout(title: "Under load", value: speed.loadedLatency.map { "\(Int($0.rounded())) ms" } ?? "–") {
                            caption(speed.responsiveness.map { "\(Int($0.rounded())) round trips a minute" } ?? "Not measured")
                        }
                    }
                    Card {
                        VStack(spacing: 7) {
                            ForEach(SpeedVerdict.verdicts(for: speed), id: \.title) { verdict in
                                HStack(spacing: 8) {
                                    Circle().fill(color(verdict.grade)).frame(width: 7, height: 7)
                                    Text(verdict.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text(verdict.detail).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    if model.history.results.count > 1 {
                        Readout(title: "Earlier", value: "\(model.history.results.count) measurements") {
                            Sparkline(scaled(model.history.results.map(\.down))).stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                                .frame(height: 22)
                            caption("Download over time · this one moved \(Int(speed.megabytes.rounded())) MB")
                        }
                    } else {
                        caption("This measurement moved \(Int(speed.megabytes.rounded())) MB.").frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    /// Two arcs on one dial: the way down outside, the way up inside.
    private var dial: some View {
        let live: (down: Double, up: Double)? = if case .measuring(let down, let up) = model.phase { (down, up) } else { nil }
        let down = live?.down ?? model.speed?.down ?? 0, up = live?.up ?? model.speed?.up ?? 0
        let top = Speed.ceiling(for: max(down, up, model.speed?.down ?? 0, 1))
        return Card {
            ZStack {
                Arc(share: 1).stroke(Theme.control, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                Arc(share: down / top).stroke(Theme.signal, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                Arc(share: 1).stroke(Theme.control, style: StrokeStyle(lineWidth: 5, lineCap: .round)).padding(15)
                Arc(share: up / top).stroke(Theme.accent.opacity(0.75), style: StrokeStyle(lineWidth: 5, lineCap: .round)).padding(15)
                VStack(spacing: 0) {
                    Text(Speed.number(down)).font(.system(size: 40, weight: .light).monospacedDigit()).foregroundStyle(Theme.primary).contentTransition(.numericText())
                    Text("Mbit/s down").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiary)
                    Text("\(Speed.number(up)) up").font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(Theme.secondary).padding(.top, 6)
                }
                .padding(.top, 14)
                Text("\(Int(top / 1_000_000))").font(.system(size: 9.5, weight: .medium)).foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(.trailing, 20)
                Text("0").font(.system(size: 9.5, weight: .medium)).foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(.leading, 30)
            }
            .frame(height: 176)
            .padding(.top, 8)
            .animation(.easeOut(duration: 0.25), value: down)
            .animation(.easeOut(duration: 0.25), value: up)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(Speed.number(down)) megabits per second down, \(Speed.number(up)) up")
        }
    }

    private func scaled(_ values: [Double]) -> [Double] {
        let top = max(values.max() ?? 1, 1)
        return values.map { $0 / top }
    }

    private func color(_ grade: SpeedVerdict.Grade) -> Color {
        switch grade {
        case .good: Theme.signal
        case .fair: Theme.tertiary
        case .poor: Theme.accent.opacity(0.35)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
    }
}

/// Three quarters of a circle, open at the bottom, filled from the left to a share.
private struct Arc: Shape {
    var share: Double

    var animatableData: Double {
        get { share }
        set { share = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = min(rect.width / 2, rect.height * 0.62) - 6
        let center = CGPoint(x: rect.midX, y: rect.minY + radius + 6)
        let start = 150.0, sweep = 240.0 * min(max(share, 0.001), 1)
        path.addArc(center: center, radius: radius, startAngle: .degrees(start), endAngle: .degrees(start + sweep), clockwise: false)
        return path
    }
}
