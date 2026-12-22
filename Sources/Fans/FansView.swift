import DesignKit
import FansCore
import Hardware
import SwiftUI

/// The Fans page: who decides, what that means at which heat, and one slider for each fan. The
/// sliders always stand where the fans are headed. Taking one is all it takes to decide oneself.
struct FansView: View {
    let model: FansModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Choice(FanPreset.allCases.map { ($0, $0.title) }, selection: model.isShaping ? .own : model.preset) { model.choose($0) }
                    .padding(.bottom, 2)
                Readout(title: "Speed by heat", value: model.heat.map { "\(Int($0.rounded())) °C" } ?? "–") {
                    HeatPlot(plan: model.shownPlan, heat: model.heat, speeds: model.fans.map { $0.share(of: $0.speed) })
                    caption(sentence)
                    if model.shownPlan != nil { caption("From \(Int(FanControl.floorStart))° the guard adds air, from \(Int(FanControl.limit))° it gives everything.") }
                }
                if !model.fans.isEmpty {
                    Card {
                        VStack(spacing: 12) {
                            ForEach(Array(model.fans.enumerated()), id: \.offset) { index, fan in slider(index, fan) }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private var sentence: String {
        if model.isShaping { return "Let go, and the fans follow." }
        return switch model.preset {
        case .system: model.holder == .boost ? "Air from 50° on, everything from 90°, until the boost ends." : "The dot is this Mac, right now. Move a slider to set a speed yourself."
        case .quiet: "As slow as they turn, for as long as the heat allows it."
        case .cool: "Air from 50° on, everything from 90°."
        case .full: "Everything they have, all the time."
        case .own: "Each fan turns as fast as you set it."
        }
    }

    private func slider(_ index: Int, _ fan: Fan) -> some View {
        Fader(symbol: "fanblades", title: model.fans.count == 1 ? "Fan" : "Fan \(index + 1)", text: speed(of: index, fan),
              value: Binding(get: { model.position(of: index) }, set: { model.move(index, to: $0) }), reached: fan.share(of: fan.speed), onEnd: model.letGo)
            .help("Turns at \(Int(fan.minimum.rounded())) to \(Int(fan.maximum.rounded())) rpm")
    }

    /// Where it is and, while it is still on its way, where it is going.
    private func speed(of index: Int, _ fan: Fan) -> String {
        let now = fan.speed < 1 ? "off" : "\(Int(fan.speed.rounded()))"
        guard let target = model.target(of: index), abs(target - fan.speed) > target * 0.05 else { return fan.speed < 1 ? now : now + " rpm" }
        return "\(now) → \(Int(target.rounded())) rpm"
    }

    private func caption(_ text: String) -> some View {
        Text(text.holdingUnits).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
    }
}

/// How fast the fans turn at which heat: the plan as a line, or one for each fan where it asks
/// different things of them, the part the guard sees to underneath, and where the Mac is right now.
private struct HeatPlot: View {
    let plan: FanPlan?
    let heat: Double?
    /// How fast each fan turns right now, as a share of what it can.
    let speeds: [Double]

    private static let heats = 30.0...100.0
    private static let height = 118.0
    /// Lines closer than that leave no room for a name between them.
    private static let room = 0.15

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            mark("Full speed")
            GeometryReader { box in
                let size = box.size
                ZStack(alignment: .topLeading) {
                    grid(size)
                    if let plan {
                        guarded(size)
                        ForEach(lines, id: \.self) { fan in
                            line(plan, fan, size).stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: fan == 0 ? [] : [5, 5]))
                            if lines.count > 1, let offset = offset(of: fan) {
                                mark("Fan \(fan + 1)").position(x: 16, y: place(0, shares[fan], size).y + offset)
                            }
                        }
                    }
                    if let heat, !speeds.isEmpty { now(heat, size) }
                }
            }
            .frame(height: Self.height)
            ZStack(alignment: .topLeading) {
                mark("Slowest")
                GeometryReader { box in
                    ForEach([50.0, 70, 90], id: \.self) { heat in mark("\(Int(heat))°").position(x: x(heat, box.size.width), y: 6) }
                }
            }
            .frame(height: 13)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heat.map { "The hottest sensor is at \(Int($0.rounded())) degrees" } ?? "No temperature")
    }

    private func x(_ heat: Double, _ width: Double) -> Double {
        (min(max(heat, Self.heats.lowerBound), Self.heats.upperBound) - Self.heats.lowerBound) / (Self.heats.upperBound - Self.heats.lowerBound) * width
    }

    private func place(_ heat: Double, _ share: Double, _ size: CGSize) -> CGPoint {
        CGPoint(x: x(heat, size.width), y: (1 - share) * size.height)
    }

    private func mark(_ text: String) -> some View {
        Text(text).font(.system(size: 9.5)).foregroundStyle(Theme.tertiary).fixedSize()
    }

    private func grid(_ size: CGSize) -> some View {
        Path { path in
            for share in [0, 0.5, 1] {
                path.move(to: place(Self.heats.lowerBound, share, size))
                path.addLine(to: place(Self.heats.upperBound, share, size))
            }
            for heat in [50.0, 70, 90] {
                path.move(to: place(heat, 0, size))
                path.addLine(to: place(heat, 1, size))
            }
        }
        .stroke(Theme.hairline, lineWidth: 1)
    }

    /// Below this line the fans never go, whatever the plan says.
    private func guarded(_ size: CGSize) -> some View {
        Path { path in
            path.move(to: place(FanControl.floorStart, 0, size))
            path.addLine(to: place(FanControl.limit, 1, size))
            path.addLine(to: place(Self.heats.upperBound, 1, size))
            path.addLine(to: place(Self.heats.upperBound, 0, size))
        }
        .fill(Theme.accent.opacity(0.16))
        .overlay(alignment: .bottomTrailing) { mark("Guard").padding(3) }
    }

    // MARK: The plan

    /// What was set for each fan, if each has a speed of its own.
    private var shares: [Double] {
        if case .levels(let shares) = plan { shares } else { [] }
    }

    /// The fans that get a line: one stands for all where they are asked the same.
    private var lines: [Int] {
        shares.contains { abs($0 - shares[0]) >= 0.01 } ? Array(shares.indices) : [0]
    }

    /// What comes out of the plan and the guard together.
    private func air(_ plan: FanPlan, _ heat: Double, _ fan: Int) -> Double {
        max(plan.share(at: heat, of: fan), FanControl.floor(at: heat))
    }

    private func line(_ plan: FanPlan, _ fan: Int, _ size: CGSize) -> Path {
        Path { path in
            for (index, heat) in stride(from: Self.heats.lowerBound, through: Self.heats.upperBound, by: 0.5).enumerated() {
                let point = place(heat, air(plan, heat, fan), size)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
    }

    /// How far from its line the name of a fan stands: above it, or below where another line or the
    /// edge is in the way. Nil if there is no room on either side.
    private func offset(of fan: Int) -> Double? {
        let own = shares[fan], others = shares.enumerated().filter { $0.offset != fan }.map { $0.element - own + ($0.offset < fan ? 0.0001 : 0) }
        if own + Self.room <= 1, !others.contains(where: { $0 > 0 && $0 < Self.room }) { return -8 }
        return own >= Self.room && !others.contains { $0 <= 0 && $0 > -Self.room } ? 8 : nil
    }

    /// The Mac as a dot at its heat and its speed, or one dot for each fan if they are apart.
    private func now(_ heat: Double, _ size: CGSize) -> some View {
        let slowest = speeds.min() ?? 0, fastest = speeds.max() ?? 0, isOne = fastest - slowest < 0.05
        let dots = isOne ? [speeds.reduce(0, +) / Double(speeds.count)] : speeds, top = place(heat, dots.max() ?? 0, size)
        // Where a line climbs past the dot, its name leans away from it.
        let climbs = plan.map { plan in lines.contains { air(plan, heat + 2, $0) > air(plan, heat, $0) } } ?? false
        return ZStack {
            ForEach(Array(dots.enumerated()), id: \.offset) { _, share in
                Circle().fill(Theme.primary).overlay(Circle().strokeBorder(Theme.surface, lineWidth: 1.5)).frame(width: 10, height: 10).position(place(heat, share, size))
            }
            Text("now").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.primary)
                .position(x: min(max(top.x - (climbs ? 10 : 0), 11), size.width - 11), y: top.y + (top.y < 18 ? 12 : -12))
        }
        .animation(.easeOut(duration: 0.6), value: speeds + [heat])
        .allowsHitTesting(false)
    }
}
