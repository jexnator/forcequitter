import SwiftUI
import TelemetryCore
import WidgetKit

/// One look at the machine, taken when the system asks the widget to refresh.
struct MachineEntry: TimelineEntry {
    let date: Date
    /// Processor load between 0 and 1.
    let load: Double
    let memoryUsed: UInt64
    let memoryTotal: UInt64
    let heat: ProcessInfo.ThermalState

    static let sample = MachineEntry(date: .now, load: 0.21, memoryUsed: 18 << 30, memoryTotal: 32 << 30, heat: .nominal)
}

/// Supplies the readings. A widget is not live: macOS decides how often it may refresh, a few
/// times an hour. So this shows how the Mac stood at a moment, and says when that was.
struct MachineProvider: TimelineProvider {
    func placeholder(in context: Context) -> MachineEntry {
        .sample
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (MachineEntry) -> Void) {
        if context.isPreview { return completion(.sample) }
        Task { completion(await Self.read()) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<MachineEntry>) -> Void) {
        Task {
            let entry = await Self.read()
            completion(Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(15 * 60))))
        }
    }

    /// A load is a difference, so the machine is looked at twice, half a second apart. The widget
    /// lives in the sandbox, where the sensor controller is out of reach: no temperatures here,
    /// but the kernel's own verdict on heat.
    private static func read() async -> MachineEntry {
        let telemetry = Telemetry(sensors: { nil })
        _ = await telemetry.snapshot()
        try? await Task.sleep(for: .milliseconds(500))
        let snapshot = await telemetry.snapshot()
        return MachineEntry(date: .now, load: snapshot.load, memoryUsed: snapshot.memoryUsed, memoryTotal: snapshot.memoryTotal, heat: snapshot.thermalState)
    }
}

struct MachineView: View {
    let entry: MachineEntry
    @Environment(\.widgetFamily) private var family

    private static let signal = Color(red: 0x7B / 255, green: 0x42 / 255, blue: 0xBC / 255)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("FORCEQUITTER").font(.system(size: 10, weight: .semibold, design: .rounded)).tracking(0.8).foregroundStyle(.secondary)
                Spacer()
                Text(entry.date, style: .time).font(.system(size: 10, design: .rounded)).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            if family == .systemSmall {
                gauge("Processor", "\(Int((entry.load * 100).rounded())) %", entry.load)
                gauge("Memory", memory, share)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    gauge("Processor", "\(Int((entry.load * 100).rounded())) %", entry.load)
                    gauge("Memory", memory, share)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("HEAT").font(.system(size: 9, weight: .semibold, design: .rounded)).tracking(0.6).foregroundStyle(.secondary)
                        Text(heat).font(.system(size: 20, weight: .light, design: .rounded))
                    }
                }
            }
        }
    }

    private func gauge(_ title: String, _ value: String, _ fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title.uppercased()).font(.system(size: 9, weight: .semibold, design: .rounded)).tracking(0.6).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(value).font(.system(size: family == .systemSmall ? 15 : 20, weight: .light, design: .rounded).monospacedDigit())
            }
            GeometryReader { box in
                Capsule(style: .circular).fill(.quaternary)
                    .overlay(alignment: .leading) { Capsule(style: .circular).fill(Self.signal).frame(width: max(box.size.width * min(max(fraction, 0), 1), 4)) }
            }
            .frame(height: 4)
        }
    }

    private var share: Double { Double(entry.memoryUsed) / Double(max(entry.memoryTotal, 1)) }
    private var memory: String { String(format: "%.1f GB", Double(entry.memoryUsed) / 1_073_741_824) }

    private var heat: String {
        switch entry.heat {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Hot"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }
}

struct MachineWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ch.jexnator.forcequitter.machine", provider: MachineProvider()) { entry in
            MachineView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Machine")
        .description("Processor, memory and heat, as they stood at the last refresh.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct ForcequitterWidgets: WidgetBundle {
    var body: some Widget {
        MachineWidget()
    }
}
