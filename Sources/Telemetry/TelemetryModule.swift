import DesignKit
import Hardware
import ModuleKit
import SwiftUI
import TelemetryCore

/// What the machine is doing: processor, memory, graphics, heat, fans, network, and who listens
/// on which port.
public enum TelemetryModule {
    public static let manifest = ModuleManifest(
        id: "telemetry", title: "Telemetry", symbol: "waveform.path.ecg",
        summary: "Shows load, memory, heat, fans, network and open ports"
    ) { TelemetryModel(context: $0) }
}

extension TelemetryModel: ForcequitterModule {
    /// One sentence on how the Mac is doing, with the worst news first.
    public var headline: Headline {
        if let notice { return notice }
        func greet(_ words: String) -> String { userName.map { "\(words), \($0)." } ?? "\(words)." }
        if area == .ports {
            let count = ports.count
            return Headline(title: count == 0 ? "Nothing is listening." : count == 1 ? "1 port is open." : "\(count) ports are open.",
                            detail: "Programs of yours that wait for connections.")
        }
        guard hasReadings else { return Headline(title: greet("One moment"), detail: "Taking a first look at the machine.") }
        let heat = summary
        if now.thermalState == .serious || now.thermalState == .critical {
            return Headline(title: greet("Running hot"), detail: heat ?? "macOS is slowing the Mac down to cool it.", isAlert: true)
        }
        if now.pressure != .normal {
            return Headline(title: greet("Memory is tight"), detail: "\(Format.size(Double(now.swapUsed))) are swapped out to disk.", isAlert: true)
        }
        return Headline(title: greet(now.load > 0.6 ? "Hard at work" : "All calm"), detail: heat)
    }

    /// The line under the headline: the hottest part and what the fans do.
    private var summary: String? {
        let parts = [now.temperatures.processor.map { "Hottest core \(Format.degrees($0))." }, fans].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var fans: String? {
        guard !now.fans.isEmpty else { return nil }
        let fastest = now.fans.map(\.speed).max() ?? 0
        return fastest < 1 ? "Fans are off." : "Fans at \(Int(fastest.rounded())) rpm."
    }

    public var scopes: [Scope] {
        Area.allCases.map { Scope(id: $0.rawValue, title: $0.title) }
    }

    public var scope: Scope.ID {
        get { area.rawValue }
        set { if let area = Area(rawValue: newValue) { self.area = area } }
    }

    public var isSearchable: Bool { area == .ports }
    public var prompt: String { "Search ports" }

    /// The readings the user put into the menu bar, each short enough to read in passing.
    public var indicators: [Indicator] {
        guard hasReadings else { return [] }
        return Reading.allCases.filter(shown.contains).compactMap { reading in
            // Each reading keeps its width while its digits change, so the menu bar does not twitch.
            let text: String? = switch reading {
            case .processor: Format.padded("\(Int((now.load * 100).rounded()))", to: 3) + "%"
            case .memory: Format.padded(String(format: "%.1f", Double(now.memoryUsed) / 1_073_741_824), to: 4) + "G"
            case .heat: now.temperatures.processor.map { Format.padded("\(Int($0.rounded()))", to: 3) + "°" }
            case .network: "↓" + Format.padded(Format.size(now.received).replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "B", with: ""), to: 4)
            }
            return text.map { Indicator(id: "telemetry.\(reading.rawValue)", text: $0) }
        }
    }

    public func view() -> AnyView {
        AnyView(TelemetryView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        var commands: [Command] = []
        // "port 3000" or ":3000": the listener on that port, to be ended.
        if let number = Self.port(in: query), let listener = ports.first(where: { $0.port == number }) {
            commands.append(Command(id: "telemetry.end.\(number)", title: "End \(listener.name) on port \(number)", icon: .symbol("xmark.circle"), isAnswer: true) { [weak self] in
                self?.end(listener)
            })
        }
        for area in Area.allCases {
            commands.append(Command(id: "telemetry.show.\(area.rawValue)", title: area == .overview ? "Show telemetry" : "Show open ports",
                                    icon: .symbol(area == .overview ? "waveform.path.ecg" : "network"), opensModule: true) { [weak self] in self?.area = area })
        }
        for reading in Reading.allCases {
            let isOn = shown.contains(reading)
            commands.append(Command(id: "telemetry.bar.\(reading.rawValue)", title: isOn ? "Take \(reading.title.lowercased()) out of the menu bar" : "Show \(reading.title.lowercased()) in the menu bar",
                                    icon: .symbol("menubar.rectangle")) { [weak self] in self?.setShown(reading, !isOn) })
        }
        return commands
    }

    /// A port number, if the query names one: the word "port" or a colon, then the number.
    static func port(in query: String) -> UInt16? {
        let text = query.lowercased().trimmingCharacters(in: .whitespaces)
        if text.hasPrefix(":") { return UInt16(text.dropFirst()) }
        let words = text.split(separator: " ")
        guard words.count == 2, words[0] == "port" else { return nil }
        return UInt16(words[1])
    }
}

struct TelemetryView: View {
    let model: TelemetryModel

    var body: some View {
        if model.area == .ports { PortList(model: model) } else { Overview(model: model) }
    }
}

/// The readings, one card each.
private struct Overview: View {
    let model: TelemetryModel

    var body: some View {
        let now = model.now
        ScrollView {
            VStack(spacing: 8) {
                Reading(title: "Processor", value: Format.percent(now.load)) {
                    HStack(alignment: .bottom, spacing: 10) {
                        HStack(alignment: .bottom, spacing: 3) {
                            ForEach(Array(now.cores.enumerated()), id: \.offset) { index, load in
                                // Efficiency cores stand apart from the performance cores by their colour.
                                Capsule().fill(now.isEfficiency.indices.contains(index) && now.isEfficiency[index] ? Theme.tertiary : Theme.signal)
                                    .frame(width: 6, height: 6 + 22 * load)
                            }
                        }
                        line(model.load.scaled(to: 1)).frame(height: 24)
                    }
                    caption(cores)
                }
                HStack(spacing: 8) {
                    Reading(title: "Memory", value: Format.size(Double(now.memoryUsed))) {
                        GeometryReader { box in
                            Capsule().fill(Theme.highlight)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(now.pressure == .normal ? Theme.signal : Theme.accent)
                                        .frame(width: box.size.width * Double(now.memoryUsed) / Double(max(now.memoryTotal, 1)))
                                }
                        }
                        .frame(height: 5)
                        caption("Pressure \(pressure) · swap \(now.swapUsed == 0 ? "0" : Format.size(Double(now.swapUsed)))")
                    }
                    Reading(title: "Graphics", value: now.graphics.map(Format.percent) ?? "–") {
                        line(model.graphics.scaled(to: 1)).frame(height: 12)
                        caption(now.graphics == nil ? "This Mac does not say" : "Load of the graphics processor")
                    }
                }
                HStack(spacing: 8) {
                    if let hottest = now.temperatures.processor {
                        Reading(title: "Hottest core", value: "\(Int(hottest.rounded())) °C") { caption(others) }
                    } else {
                        // Every Mac has a verdict on its own heat, also one that hands out no degrees.
                        Reading(title: "Heat", value: heat) { caption("This Mac hands out no temperatures") }
                    }
                    Reading(title: "Fans", value: now.fans.isEmpty ? "None" : "\(Int((now.fans.map(\.speed).max() ?? 0).rounded())) rpm") { caption(fans) }
                }
                Reading(title: "Network", value: Format.rate(now.received) + " ↓") {
                    line(model.traffic.scaled()).frame(height: 22)
                    caption("\(Format.rate(now.sent)) up")
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("IN THE MENU BAR").font(.system(size: 10, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.tertiary)
                        HStack(spacing: 6) {
                            ForEach(TelemetryModel.Reading.allCases, id: \.self) { reading in
                                let isOn = model.shown.contains(reading)
                                Button { model.setShown(reading, !isOn) } label: {
                                    Text(reading.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(isOn ? Theme.onSignal : Theme.secondary)
                                        .padding(.horizontal, 11)
                                        .frame(height: 26)
                                        .background(isOn ? Theme.signal : Theme.control, in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(Pressable())
                                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func line(_ values: [Double]) -> some View {
        Sparkline(values).stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
    }

    private var cores: String {
        let efficient = model.now.isEfficiency.filter { $0 }.count, total = model.now.cores.count
        return efficient == 0 ? "\(total) cores" : "\(total - efficient) performance · \(efficient) efficiency cores"
    }

    private var pressure: String {
        switch model.now.pressure {
        case .normal: "normal"
        case .warning: "high"
        case .critical: "critical"
        }
    }

    private var heat: String {
        switch model.now.thermalState {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Hot"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }

    /// The other parts that report a temperature. A part that is asleep reports none.
    private var others: String {
        let temperatures = model.now.temperatures
        let parts = [temperatures.graphics.map { "GPU \(Format.degrees($0))" }, temperatures.battery.map { "battery \(Format.degrees($0))" },
                     temperatures.storage.map { "SSD \(Format.degrees($0))" }].compactMap { $0 }
        // Two fit next to each other; the graphics processor comes first when it is awake.
        return parts.isEmpty ? "No other sensor answers" : parts.prefix(2).joined(separator: " · ")
    }

    private var fans: String {
        let fans = model.now.fans
        guard let fastest = fans.max(by: { $0.speed < $1.speed }) else { return "Cooled without moving parts" }
        if fastest.speed < 1 { return fans.count == 1 ? "Off · macOS in control" : "All off · macOS in control" }
        return fastest.maximum > 0 ? "of \(Int(fastest.maximum.rounded())) · macOS in control" : "macOS in control"
    }
}

/// One reading: what it is, its value, and whatever shows it best.
private struct Reading<Content: View>: View {
    let title: String
    let value: String
    @ViewBuilder let content: Content

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.tertiary).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(value).font(.system(size: 19, weight: .light).monospacedDigit()).foregroundStyle(Theme.primary).lineLimit(1).fixedSize()
                }
                content
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Who listens on which port, with the way to end it.
private struct PortList: View {
    let model: TelemetryModel

    var body: some View {
        let ports = model.visiblePorts
        if ports.isEmpty {
            EmptyState(model.ports.isEmpty ? "No program of yours is waiting for connections." : "No match for “\(model.query)”.")
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(ports) { port in
                        ListRow(title: ":\(String(port.port))  \(port.name)", detail: "pid \(port.pid) · " + (port.isLocal ? "this Mac only" : "open to the network"),
                                detailTint: port.isLocal ? Theme.tertiary : Theme.accent) {
                            FileIcon(port.path)
                        } trailing: {
                            PillButton("End") { model.end(port) }.accessibilityLabel("End \(port.name) on port \(port.port)")
                        }
                        .help(port.path)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
        }
    }
}
