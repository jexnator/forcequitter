import DesignKit
import FansCore
import Hardware
import SwiftUI

struct FansView: View {
    let model: FansModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Choice(FanPreset.allCases.map { ($0, $0.title) }, selection: model.preset) { model.choose($0) }
                    .padding(.bottom, 2)
                Readout(title: "Speed by heat", value: model.heat.map { "\(Int($0.rounded())) °C" } ?? "–") {
                    HeatPlot(model: model, plan: plan, speed: speed)
                    caption(sentence)
                    if plan != nil { caption("The guard sees to more air from \(Int(FanControl.floorStart))°, and to all of it from \(Int(FanControl.limit))°.") }
                }
                if !model.fans.isEmpty {
                    Card {
                        VStack(spacing: 9) {
                            ForEach(Array(model.fans.enumerated()), id: \.offset) { index, fan in row(index, fan) }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    /// What the fans go by. Nil while somebody decides whose plan is not known.
    private var plan: FanPlan? { model.plan(for: model.preset) ?? (model.holder == .boost ? .cool : nil) }

    /// How fast the fans turn right now, as a share of what they can.
    private var speed: Double? {
        let shares = model.fans.map(\.share)
        return shares.isEmpty ? nil : shares.reduce(0, +) / Double(shares.count)
    }

    private var sentence: String {
        switch model.preset {
        case .system: model.holder == .boost ? "Air from 50° on, everything from 90°, until the boost ends." : "The dot is this Mac, right now. Choose who decides."
        case .quiet: "As slow as they turn, for as long as the heat allows it."
        case .cool: "Air from 50° on, everything from 90°."
        case .full: "Everything they have, all the time."
        case .own: "\(Int((model.curve.level * 100).rounded())) % up to \(Int(model.curve.start))°, everything from \(Int(model.curve.full))°. Drag the points to change it."
        }
    }

    private func row(_ index: Int, _ fan: Fan) -> some View {
        let target = model.report.flatMap { $0.targets.indices.contains(index) ? $0.targets[index] : nil }
        return HStack(spacing: 10) {
            Text(model.fans.count == 1 ? "Fan" : "Fan \(index + 1)").font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(Theme.primary).fixedSize()
            Meter(fan.share)
            Text(speed(of: fan, target)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondary).fixedSize()
        }
        .help("Turns at \(Int(fan.minimum.rounded())) to \(Int(fan.maximum.rounded())) rpm")
        .accessibilityElement(children: .combine)
    }

    /// Where it is and, while it is still on its way, where it is going.
    private func speed(of fan: Fan, _ target: Double?) -> String {
        let now = fan.speed < 1 ? "off" : "\(Int(fan.speed.rounded()))"
        guard let target, abs(target - fan.speed) > target * 0.05 else { return fan.speed < 1 ? now : now + " rpm" }
        return "\(now) → \(Int(target.rounded())) rpm"
    }

    private func caption(_ text: String) -> some View {
        Text(text.holdingUnits).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
    }
}

private extension Fan {
    /// Between the slowest it can turn and the fastest.
    var share: Double {
        maximum > minimum ? min(max((speed - minimum) / (maximum - minimum), 0), 1) : 0
    }
}

/// How fast the fans turn at which heat: the plan as a line, the part the guard sees to
/// underneath, and where the Mac is right now. The user's own curve can be taken by its points.
private struct HeatPlot: View {
    let model: FansModel
    let plan: FanPlan?
    /// How fast the fans turn right now, as a share of what they can.
    let speed: Double?

    /// What can be moved about the own curve.
    private enum Grip: CaseIterable { case level, start, full }

    @State private var held: Grip?

    private static let heats = 30.0...100.0
    private static let height = 136.0
    private static let space = "plot"

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            mark("Full speed")
            GeometryReader { box in
                let size = box.size
                ZStack(alignment: .topLeading) {
                    grid(size)
                    if let plan {
                        guarded(size)
                        line(plan, size).stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                    if let heat = model.heat, let speed { now(heat, speed, size) }
                    if model.preset == .own { ForEach(Grip.allCases, id: \.self) { grip($0, size) } }
                }
                .coordinateSpace(.named(Self.space))
                .contentShape(Rectangle().inset(by: -8))
                .gesture(drag(size), isEnabled: model.preset == .own)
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

    /// What comes out of the plan and the guard together.
    private func line(_ plan: FanPlan, _ size: CGSize) -> Path {
        Path { path in
            for (index, heat) in stride(from: Self.heats.lowerBound, through: Self.heats.upperBound, by: 0.5).enumerated() {
                let point = place(heat, max(plan.share(at: heat), FanControl.floor(at: heat)), size)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
    }

    private func now(_ heat: Double, _ speed: Double, _ size: CGSize) -> some View {
        let point = place(heat, speed, size)
        return ZStack {
            Circle().fill(Theme.primary).overlay(Circle().strokeBorder(Theme.surface, lineWidth: 1.5)).frame(width: 10, height: 10).position(point)
            Text("now").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.primary)
                .position(x: min(max(point.x, 11), size.width - 11), y: point.y + (point.y < 18 ? 12 : -12))
        }
        .animation(.easeOut(duration: 0.6), value: point)
        .allowsHitTesting(false)
    }

    // MARK: The own curve

    private func spot(_ grip: Grip, _ size: CGSize) -> CGPoint {
        switch grip {
        case .level: place(Self.heats.lowerBound, model.curve.level, size)
        case .start: place(model.curve.start, model.curve.level, size)
        case .full: place(model.curve.full, 1, size)
        }
    }

    private func grip(_ grip: Grip, _ size: CGSize) -> some View {
        let isHeld = held == grip
        return Circle().fill(Theme.signal).overlay(Circle().strokeBorder(Theme.onSignal, lineWidth: 2)).frame(width: 13, height: 13)
            .scaleEffect(isHeld ? 1.25 : 1)
            .animation(.easeOut(duration: 0.12), value: isHeld)
            .keyTarget(activate: {}, adjust: { step in
                model.shape { curve in
                    switch grip {
                    case .level: curve.setLevel(curve.level + Double(step) * 0.05)
                    case .start: curve.setStart(curve.start + Double(step))
                    case .full: curve.setFull(curve.full + Double(step))
                    }
                }
                model.keepShape()
            })
            .accessibilityLabel(["Steady speed", "Steady up to", "Full speed from"][Grip.allCases.firstIndex(of: grip)!])
            .position(spot(grip, size))
    }

    /// The point the hand means, if it came down close to one.
    private func nearest(to hand: CGPoint, _ size: CGSize) -> Grip? {
        let distances = Grip.allCases.map { grip in (grip, hypot(spot(grip, size).x - hand.x, spot(grip, size).y - hand.y)) }
        return distances.min { $0.1 < $1.1 }.flatMap { $0.1 < 26 ? $0.0 : nil }
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { drag in
                guard let grip = held ?? nearest(to: drag.startLocation, size) else { return }
                held = grip
                let heat = Self.heats.lowerBound + drag.location.x / size.width * (Self.heats.upperBound - Self.heats.lowerBound), share = 1 - drag.location.y / size.height
                model.shape { curve in
                    if grip != .full { curve.setLevel(share) }
                    if grip == .start { curve.setStart(heat) }
                    if grip == .full { curve.setFull(heat) }
                }
            }
            .onEnded { _ in
                guard held != nil else { return }
                held = nil
                model.keepShape()
            }
    }
}
