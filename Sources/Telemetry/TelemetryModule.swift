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
        summary: "How the Mac is doing, and who is behind it"
    ) { TelemetryModel(context: $0) }
}

extension TelemetryModel: ForcequitterModule {
    /// One sentence on how the Mac is doing, with the worst news first and who is behind it.
    public var headline: Headline {
        if let notice { return notice }
        func greet(_ words: String) -> String { userName.map { "\(words), \($0)." } ?? "\(words)." }
        if area == .ports { return ports.map(Self.describe) ?? Headline(title: greet("One moment"), detail: "Looking for programs that wait for connections.") }
        if area == .bar {
            return shown.isEmpty ? Headline(title: "Keep an eye on it.", detail: "Pick what the menu bar shows next to the mark.")
                : Headline(title: shown.count == 1 ? "1 reading in the menu bar." : "\(shown.count) readings in the menu bar.",
                           detail: "Read every \(Int(Self.pace.menuBar)) s while the panel is closed.")
        }
        guard hasReadings else { return Headline(title: greet("One moment"), detail: "Taking a first look at the machine.") }
        /// Something is out of the ordinary: who causes it comes before the figures, with the way there.
        func trouble(_ words: String, _ cause: String?, _ taker: Taker?, sortedBy order: String, isAlert: Bool = true) -> Headline {
            Headline(title: greet(words), detail: [cause, summary].compactMap { $0 }.first, isAlert: isAlert,
                     offer: taker.flatMap { way(order, $0.path) }.map { Headline.Offer("Show it", run: $0) })
        }
        let busiest = takers.processor.first
        let load = busiest.map { "\($0.name) takes \(Format.cores($0.amount)) of \(now.cores.count) cores." }
        if now.thermalState == .serious || now.thermalState == .critical {
            return trouble("Running hot", load ?? "macOS is slowing the Mac down to cool it.", busiest, sortedBy: "load")
        }
        if now.pressure != .normal {
            let largest = takers.memory.first
            let parts = [largest.map { "\($0.name) holds \(Format.size($0.amount))." }, now.swapUsed > 0 ? "\(Format.size(Double(now.swapUsed))) are swapped out." : nil].compactMap { $0 }
            return trouble("Memory is tight", parts.isEmpty ? nil : parts.joined(separator: " "), largest, sortedBy: "memory")
        }
        return now.load > 0.6 ? trouble("Hard at work", load, busiest, sortedBy: "load", isAlert: false) : Headline(title: greet("All calm"), detail: summary)
    }

    /// The hottest part and what the fans do.
    private var summary: String? {
        let parts = [now.temperatures.processor.map { "Hottest core \(Format.degrees($0))." }, fans].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var fans: String? {
        guard !now.fans.isEmpty else { return nil }
        let fastest = now.fans.map(\.speed).max() ?? 0
        return fastest < 1 ? "Fans are off." : "Fans at \(Int(fastest.rounded())) rpm."
    }

    /// What can be reached from outside comes first.
    private static func describe(_ ports: [ListeningPort]) -> Headline {
        let open = ports.filter { !$0.isLocal }.count, rest = ports.count - open
        func count(_ number: Int) -> String { number == 1 ? "1 port" : "\(number) ports" }
        if ports.isEmpty { return Headline(title: "Nothing is listening.", detail: "No program on this Mac waits for connections.") }
        if open == 0 { return Headline(title: "Closed to the network.", detail: "\(count(rest)) \(rest == 1 ? "answers" : "answer") this Mac only.") }
        return Headline(title: "\(count(open)) open to the network.", detail: rest == 0 ? nil : "\(rest) more \(rest == 1 ? "answers" : "answer") this Mac only.")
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
            let id = "telemetry.\(reading.rawValue)"
            // Each reading keeps its width through the values it usually has, so the menu bar does
            // not twitch. Room is not kept for the rare third digit: that would be a gap all day.
            switch reading {
            case .processor:
                let cores = Self.bars(bar.cores, isMinor: bar.isSlower)
                return Indicator(id: id, text: Format.padded("\(Int((bar.load * 100).rounded()))", to: 2) + "%", gauge: .bars(cores.values, isMinor: cores.isMinor),
                                 isAlert: bar.load >= 0.9)
            case .memory:
                return Indicator(id: id, text: Format.padded(String(format: "%.1f", Double(bar.memoryUsed) / 1_073_741_824), to: 4) + "G",
                                 gauge: .ring(Double(bar.memoryUsed) / Double(max(bar.memoryTotal, 1))), isAlert: bar.pressure != .normal)
            case .heat:
                // A Mac that hands out no temperature has no such reading, instead of a made-up one.
                guard let heat = bar.temperatures.processor else { return nil }
                return Indicator(id: id, text: Format.padded("\(Int(heat.rounded()))", to: 2) + "°", gauge: .column((heat - 30) / 70), isAlert: heat >= 90)
            case .network:
                return Indicator(id: id, text: "↓" + Format.padded(Format.brief(bar.received), to: 4), gauge: .trace(barTraffic))
            }
        }
    }

    /// The cores as bars for the menu bar: one each, or groups of neighbours on a Mac with more
    /// cores than fit.
    static func bars(_ cores: [Double], isMinor: [Bool], limit: Int = 12) -> (values: [Double], isMinor: [Bool]) {
        guard cores.count > limit else { return (cores, cores.indices.map { isMinor.indices.contains($0) && isMinor[$0] }) }
        let size = Int((Double(cores.count) / Double(limit)).rounded(.up))
        let groups = stride(from: 0, to: cores.count, by: size).map { Array($0..<min($0 + size, cores.count)) }
        return (groups.map { group in group.map { cores[$0] }.reduce(0, +) / Double(group.count) },
                groups.map { group in group.allSatisfy { isMinor.indices.contains($0) && isMinor[$0] } })
    }

    public func view() -> AnyView {
        AnyView(TelemetryView(model: self))
    }

    public var example: String? { "port 3000" }

    public func commands(matching query: String) -> [Command] {
        var commands: [Command] = []
        // "port 3000" or ":3000": who holds that port, and what can be done about it.
        if let number = Self.port(in: query), let ports {
            let holders = ports.filter { $0.port == number }
            commands += holders.map { listener in
                if let service = listener.service {
                    return Command(id: "telemetry.service.\(listener.id)", title: "\(service.rawValue) holds port \(number)", detail: "Opens its switch in System Settings",
                                   icon: .symbol("gearshape"), isAnswer: true) { [weak self] in self?.openSettings(service) }
                }
                guard listener.isOwn else {
                    return Command(id: "telemetry.other.\(listener.id)", title: "\(listener.name) holds port \(number)", detail: "Belongs to another user", icon: .file(listener.icon),
                                   opensModule: true, isAnswer: true) { [weak self] in self?.area = .ports }
                }
                return Command(id: "telemetry.end.\(listener.id)", title: "End \(listener.name) on port \(number)", detail: listener.place, icon: .symbol("xmark.circle"),
                               opensModule: true, isAnswer: true) { [weak self] in
                    // How it went is told where the ports are.
                    self?.area = .ports
                    self?.end(listener)
                }
            }
            if holders.isEmpty {
                commands.append(Command(id: "telemetry.free", title: "Port \(number) is free", detail: "Shows who holds the others", icon: .symbol("checkmark.circle"),
                                        opensModule: true, isAnswer: true) { [weak self] in self?.area = .ports })
            }
        }
        let places: [(Area, String, String)] = [(.overview, "Show telemetry", "waveform.path.ecg"), (.ports, "Show open ports", "network"),
                                                (.bar, "Choose what the menu bar shows", "menubar.rectangle")]
        commands += places.map { area, title, symbol in
            Command(id: "telemetry.show.\(area.rawValue)", title: title, icon: .symbol(symbol), opensModule: true) { [weak self] in self?.area = area }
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
        switch model.area {
        case .overview: Overview(model: model)
        case .ports: PortList(model: model)
        case .bar: BarList(model: model)
        }
    }
}

/// The readings, one card each, with who is behind them.
private struct Overview: View {
    let model: TelemetryModel

    var body: some View {
        let now = model.now, takers = model.takers
        ScrollView {
            VStack(spacing: 8) {
                Readout(title: "Processor", value: model.hasReadings ? Format.percent(now.load) : "–", way: model.way("load", takers.processor.first?.path)) {
                    HStack(alignment: .bottom, spacing: 10) {
                        HStack(alignment: .bottom, spacing: 3) {
                            ForEach(Array(now.cores.enumerated()), id: \.offset) { index, load in
                                // Efficiency cores stand apart from the performance cores by their colour.
                                Capsule(style: .circular).fill(now.isSlower.indices.contains(index) && now.isSlower[index] ? Theme.tertiary : Theme.signal)
                                    .frame(width: 6, height: 6 + 22 * load)
                            }
                        }
                        line(model.load.scaled(to: 1)).frame(height: 24)
                    }
                    who(takers.processor, else: cores) { "\(Format.cores($0)) cores" }
                }
                CardRow {
                    Readout(title: "Memory", value: Format.size(Double(now.memoryUsed)), way: model.way("memory", takers.memory.first?.path)) {
                        Meter(Double(now.memoryUsed) / Double(max(now.memoryTotal, 1)), tint: now.pressure == .normal ? Theme.signal : Theme.accent).padding(.vertical, 4)
                        fitting(memory)
                        who(takers.memory, else: " ", Format.size)
                    }
                    Readout(title: "Graphics", value: now.graphics.map(Format.percent) ?? "–", way: takers.graphics.first.flatMap { model.way("name", $0.path) }) {
                        line(model.graphics.scaled(to: 1)).frame(minHeight: 12, maxHeight: .infinity)
                        who(takers.graphics, else: now.graphics == nil ? "This Mac does not say" : "No program stands out", Format.percent)
                    }
                }
                CardRow {
                    if let hottest = now.temperatures.processor {
                        Readout(title: "Hottest core", value: "\(Int(hottest.rounded())) °C") { caption(others) }
                    } else {
                        // Every Mac has a verdict on its own heat, also one that hands out no degrees.
                        Readout(title: "Heat", value: heat) { caption("This Mac hands out no temperatures") }
                    }
                    Readout(title: "Fans", value: now.fans.isEmpty ? "None" : "\(Int((now.fans.map(\.speed).max() ?? 0).rounded())) rpm", way: model.fansWay) { caption(fans) }
                }
                Readout(title: "Network", value: model.hasReadings ? "↓ \(Format.rate(now.received))  ↑ \(Format.rate(now.sent))" : "–") {
                    let peak = max(model.traffic.values.max() ?? 0, model.upload.values.max() ?? 0, 1)
                    ZStack {
                        line(model.upload.scaled(to: peak), tint: Theme.tertiary)
                        line(model.traffic.scaled(to: peak))
                    }
                    .frame(height: 22)
                    who(takers.network, else: "No program stands out", Format.rate)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func line(_ values: [Double], tint: Color = Theme.accent) -> some View {
        Sparkline(values, room: model.load.capacity).stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
    }

    /// As much of a list as fits on the line, but always its beginning.
    private func fitting(_ parts: [String]) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(stride(from: parts.count, through: 1, by: -1)), id: \.self) { caption(parts.prefix($0).joined(separator: " · ")).fixedSize() }
            caption(parts.first ?? "").truncationMode(.middle)
        }
    }

    /// The programs behind a reading.
    private func who(_ takers: [Taker], else nobody: String, _ write: (Double) -> String) -> some View {
        fitting(takers.isEmpty ? [nobody] : takers.map { "\($0.name) \(write($0.amount))" })
    }

    private var cores: String {
        let total = model.now.cores.count, slower = model.now.isSlower.count { $0 }, kinds = model.now.coreKinds.map { $0.lowercased() }
        return slower == 0 || kinds.count != 2 ? "\(total) cores" : "\(total - slower) \(kinds[0]) · \(slower) \(kinds[1]) cores"
    }

    /// How much there is, and whether the Mac has to make do.
    private var memory: [String] {
        // A Mac is sold with whole gigabytes.
        let now = model.now, total = "of \(now.memoryTotal >> 30) GB"
        let pressure = now.pressure == .normal ? nil : now.pressure == .warning ? "tight" : "critical"
        return [total, pressure, now.swapUsed == 0 ? nil : "swap \(Format.size(Double(now.swapUsed)))"].compactMap { $0 }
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
        guard let fastest = model.now.fans.max(by: { $0.speed < $1.speed }) else { return "Cooled without moving parts" }
        let who = model.now.fans.contains(where: \.isHeld) ? "held by hand" : "macOS in control"
        if fastest.speed < 1 { return "Off · \(who)" }
        return fastest.maximum > 0 ? "of \(Int(fastest.maximum.rounded())) · \(who)" : who
    }
}

/// Who listens on which port, what the network can reach first, each with what can be done about it.
private struct PortList: View {
    let model: TelemetryModel

    var body: some View {
        let groups = model.portGroups
        if groups.isEmpty {
            EmptyState(!model.query.isEmpty ? "No match for “\(model.query)”." : model.ports == nil ? "" : "No program is waiting for connections.")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(groups, id: \.title) { group in
                        SectionTitle(group.title)
                        ForEach(group.ports) { port in
                            ListRow(title: ":\(String(port.port))  \(port.service?.rawValue ?? port.name)", detail: port.place) {
                                if let service = port.service { SymbolIcon(service.symbol) } else { FileIcon(port.icon) }
                            } trailing: {
                                if let service = port.service {
                                    PillButton("Settings") { model.openSettings(service) }.accessibilityLabel("Switch \(service.rawValue) on or off in System Settings")
                                } else if port.isOwn {
                                    PillButton("End") { model.end(port) }.accessibilityLabel("End \(port.name) on port \(port.port)")
                                } else if let way = model.way("name", port.path) {
                                    PillButton("Show", action: way).accessibilityLabel("Show \(port.name) in Processes")
                                }
                            }
                            .help(port.path)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
        }
    }
}

/// What the menu bar shows next to the mark. It hangs right above the panel, so every switch
/// shows at once what it does.
private struct BarList: View {
    let model: TelemetryModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(TelemetryModel.Reading.allCases, id: \.self) { reading in
                    let isMissing = reading == .heat && model.now.temperatures.processor == nil && model.hasReadings
                    ListRow(title: reading.title, detail: isMissing ? "This Mac hands out no temperatures" : reading.look) {
                        SymbolIcon(reading.symbol)
                    } trailing: {
                        Toggle(reading.title, isOn: Binding(get: { model.shown.contains(reading) }, set: { model.setShown(reading, $0) })).toggleStyle(SwitchStyle())
                    }
                }
                Text("A reading turns violet when it is out of the ordinary: a busy processor, tight memory, a hot core.".holdingUnits)
                    .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).padding(.horizontal, 10).padding(.top, 8)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
    }
}

private extension TelemetryModel.Reading {
    var symbol: String {
        switch self {
        case .processor: "cpu"
        case .memory: "memorychip"
        case .heat: "thermometer.medium"
        case .network: "arrow.down"
        }
    }

    /// How it looks up there.
    var look: String {
        switch self {
        case .processor: "The load in percent, and a bar for every core"
        case .memory: "The gigabytes in use, and a ring that fills"
        case .heat: "The hottest core, and a thermometer"
        case .network: "What comes in per second, and a line of it"
        }
    }
}
