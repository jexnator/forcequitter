import BatteryCore
import DesignKit
import ModuleKit
import ProcessesCore
import SwiftUI

struct BatteryView: View {
    let model: BatteryModel

    var body: some View {
        if let reading = model.reading {
            ScrollView {
                VStack(spacing: 8) {
                    Readout(title: "Charge", value: "\(reading.charge) %") {
                        Cell(charge: reading.charge, limit: model.facts.limit, target: model.isDraining ? model.target : nil,
                             arrival: model.timeToTarget.map { model.clock($0) }, sign: sign(reading))
                    }
                    Card {
                        VStack(spacing: 10) {
                            PowerFlow(reading: reading, isDraining: model.isDraining)
                            if let hardest = model.hardest {
                                Rectangle().fill(Theme.hairline).frame(height: 1)
                                WorkerLine(worker: hardest, way: model.way)
                            }
                        }
                    }
                    CardRow {
                        Readout(title: "Health", value: model.facts.health.map { "\($0) %" } ?? "–") {
                            caption(model.facts.condition.map { "\($0), says macOS" } ?? "Of what it held when new")
                            if let cycles = reading.cycles { caption(reading.ratedCycles.map { "\(cycles) of \($0) cycles" } ?? "\(cycles) cycles") }
                        }
                        .help("What it still holds of what it held when it was new")
                        Readout(title: "Heat", value: reading.temperature.map { "\(Int($0.rounded())) °C" } ?? "–") {
                            caption(reading.temperature == nil ? "This Mac does not say" : "Its hottest cell")
                            if reading.temperature != nil { caption("Too warm from \(Int(Drain.warm))°") }
                        }
                    }
                    Card {
                        VStack(spacing: 0) {
                            if model.canSave {
                                ListRow(title: "Low Power Mode", detail: reading.isOnAdapter ? "Runs slower, cooler and quieter" : "Lasts longer, runs slower",
                                        detailTint: model.isSaving ? Theme.accent : Theme.tertiary) {
                                    SymbolIcon("leaf")
                                } trailing: {
                                    Toggle("Low Power Mode", isOn: Binding(get: { model.isSaving }, set: { model.setSaving($0) })).toggleStyle(SwitchStyle())
                                }
                            }
                            ListRow(title: "Charge limit" + (model.facts.limit.map { " \($0) %" } ?? ""), detail: "Set in macOS under Charging") {
                                SymbolIcon("gauge.with.needle")
                            } trailing: {
                                PillButton("Settings") { model.openSettings() }
                            }
                        }
                        .padding(-6)
                    }
                    if model.world.canDrain { discharge(reading) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        } else {
            EmptyState("Asking the battery.")
        }
    }

    private func discharge(_ reading: BatteryReading) -> some View {
        Card {
            VStack(spacing: 8) {
                Fader(symbol: "battery.50percent", title: "Use the battery down to", text: "\(model.target) %",
                      value: Binding(get: { model.targetShare }, set: { model.targetShare = $0 })) { model.setTarget() }
                HStack(alignment: .center, spacing: 10) {
                    Text(prospect(reading).holdingUnits).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    let isPointless = !model.isDraining && (!reading.isOnAdapter || reading.charge <= model.target)
                    PillButton(model.isDraining ? "Stop" : "Start") { model.isDraining ? model.stop() : model.drain() }
                        .disabled(model.isBusy || isPointless)
                        .opacity(isPointless ? 0.45 : 1)
                }
            }
        }
    }

    /// What a discharge comes to: how long it takes, and what happens after it.
    private func prospect(_ reading: BatteryReading) -> String {
        guard reading.charge > model.target else { return "It is at \(reading.charge) % already." }
        guard reading.isOnAdapter || model.isDraining else { return "For a Mac that is plugged in. Now it runs on the battery anyway." }
        let time = model.timeToTarget.map { "About \(BatteryModel.span($0))" }
        if model.isDraining { return "\(time.map { $0 + " to go" } ?? "Under way"), with the adapter set aside. The Mac stays awake." }
        return "\(time.map { $0 + ", although it is plugged in" } ?? "Although it is plugged in"). Then macOS charges it\(model.facts.limit.map { " to \($0) %" } ?? "") again."
    }

    /// The sign macOS draws into a battery that is plugged in.
    private func sign(_ reading: BatteryReading) -> String? {
        reading.isCharging ? "bolt.fill" : reading.isOnAdapter ? "powerplug.fill" : nil
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
    }
}

/// A battery as wide as the page: what is in it, the limit macOS keeps, and the level a
/// discharge runs down to.
private struct Cell: View {
    let charge: Int
    let limit: Int?
    let target: Int?
    /// When it will be down to that level.
    let arrival: String?
    let sign: String?

    var body: some View {
        // While a discharge runs, the level it runs to is the news.
        let limit = target == nil ? limit : nil
        GeometryReader { box in
            let width = box.size.width - 6, room = width - 8
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.tertiary.opacity(0.55), lineWidth: 1.5).frame(width: width, height: 28)
                RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Theme.signal)
                    .frame(width: max(room * Double(charge) / 100, 5), height: 20).offset(x: 4, y: 4)
                UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: 3, topTrailingRadius: 3)
                    .fill(Theme.tertiary.opacity(0.55)).frame(width: 3, height: 10).offset(x: width + 2, y: 9)
                if let sign, charge >= 10 {
                    Text(Image(systemName: sign)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.onSignal).frame(height: 28).offset(x: 13)
                }
                if let limit { mark(limit, "Limit \(limit) %", at: 4 + room * Double(limit) / 100, of: box.size.width, tint: Theme.tertiary) }
                if let target { mark(target, "Down to \(target) %\(arrival.map { " at about \($0)" } ?? "")", at: 4 + room * Double(target) / 100, of: box.size.width, tint: Theme.accent) }
            }
        }
        .frame(height: limit != nil || target != nil ? 46 : 28)
        .accessibilityHidden(true)
    }

    /// A line through the battery and its name underneath, held inside the page.
    private func mark(_ level: Int, _ name: String, at x: Double, of width: Double, tint: Color) -> some View {
        ZStack(alignment: .topLeading) {
            // White on what is full, and in its own colour where the battery is empty.
            Rectangle().fill(level < charge ? Theme.onSignal.opacity(0.85) : tint).frame(width: 1.5, height: 28).offset(x: x - 0.75)
            Text(name).font(.system(size: 10.5)).foregroundStyle(tint).fixedSize()
                .alignmentGuide(.leading) { -min(max(x - $0.width / 2, 0), width - $0.width) }
                .offset(y: 32)
        }
    }
}

/// Where the power comes from and where it goes: the adapter, the Mac and the battery, and what
/// flows between them.
private struct PowerFlow: View {
    let reading: BatteryReading
    let isDraining: Bool

    var body: some View {
        ZStack(alignment: .top) {
            GeometryReader { box in
                let third = box.size.width / 3
                Wire(way: reading.isOnAdapter && !isDraining && (reading.supply ?? 1) >= 0.5 ? 1 : 0).frame(width: third - 46, height: 30).offset(x: third / 2 + 23)
                Wire(way: flow > 0 ? 1 : flow < 0 ? -1 : 0).frame(width: third - 46, height: 30).offset(x: third * 1.5 + 23)
            }
            .frame(height: 30)
            HStack(alignment: .top, spacing: 0) {
                node("powerplug", reading.adapterWatts.map { "\($0) W adapter" } ?? "Adapter", isDraining ? "set aside" : reading.isOnAdapter ? watts(reading.supply).map { "gives \($0)" } ?? "plugged in" : "not plugged in",
                     isLit: reading.isOnAdapter && !isDraining)
                node("laptopcomputer", "Mac", watts(reading.load).map { "uses \($0)" } ?? "does not say", isLit: true)
                node("battery.75percent", "Battery", flow == 0 ? "rests" : "\(flow > 0 ? "takes" : reading.isOnAdapter ? "adds" : "gives") \(watts(abs(flow)) ?? "")", isLit: flow != 0)
            }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
    }

    /// Watts into the battery or out of it. Less than half a watt is none: it only trembles.
    private var flow: Double { reading.flow.flatMap { abs($0) >= 0.5 ? $0 : nil } ?? 0 }

    private func watts(_ value: Double?) -> String? {
        value.map { $0 < 9.95 ? String(format: "%.1f W", $0) : "\(Int($0.rounded())) W" }
    }

    private func node(_ symbol: String, _ title: String, _ text: String, isLit: Bool) -> some View {
        VStack(spacing: 1) {
            SymbolIcon(symbol).opacity(isLit ? 1 : 0.45).padding(.bottom, 4)
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(isLit ? Theme.primary : Theme.tertiary)
            Text(text).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.tertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The line between two of them: an arrow the way the power flows, dots while none does.
private struct Wire: View {
    /// 1 to the right, -1 to the left, 0 for none.
    let way: Int

    var body: some View {
        GeometryReader { box in
            let middle = box.size.height / 2, width = box.size.width
            if way == 0 {
                Path { path in
                    path.move(to: CGPoint(x: 2, y: middle))
                    path.addLine(to: CGPoint(x: width - 2, y: middle))
                }
                .stroke(Theme.tertiary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [0.1, 5]))
            } else {
                Path { path in
                    path.move(to: CGPoint(x: 1, y: middle))
                    path.addLine(to: CGPoint(x: width - 1, y: middle))
                    path.move(to: CGPoint(x: width - 6, y: middle - 4.5))
                    path.addLine(to: CGPoint(x: width - 1, y: middle))
                    path.addLine(to: CGPoint(x: width - 6, y: middle + 4.5))
                }
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .scaleEffect(x: CGFloat(way))
            }
        }
    }
}

/// Who works hardest right now. Leads to it, where it can be looked into or ended.
private struct WorkerLine: View {
    let worker: Worker
    let way: (@MainActor () -> Void)?

    var body: some View {
        if let way {
            Button(action: way) { line.contentShape(Rectangle()) }.buttonStyle(Pressable()).keyTarget(.rounded(8), activate: way)
        } else {
            line
        }
    }

    private var line: some View {
        HStack(spacing: 7) {
            FileIcon(worker.path).frame(width: 16, height: 16)
            Text(worker.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1).truncationMode(.middle)
            Text("works hardest").font(.system(size: 12)).foregroundStyle(Theme.tertiary).fixedSize()
            Spacer(minLength: 6)
            Text(worker.cores < 9.95 ? String(format: "%.1f cores", worker.cores) : "\(Int(worker.cores.rounded())) cores")
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondary).fixedSize()
            if way != nil { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.tertiary) }
        }
        .accessibilityElement(children: .combine)
    }
}
