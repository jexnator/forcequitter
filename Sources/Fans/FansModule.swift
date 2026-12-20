import DesignKit
import FansCore
import Hardware
import ModuleKit
import SwiftUI

/// Fan speeds: macOS's own control, two presets and a fixed speed, with a guard that is not a setting.
public enum FansModule {
    public static let manifest = ModuleManifest(
        id: "fans", title: "Fans", symbol: "fanblades",
        summary: "Cool, full or a speed of your own, guarded at 95°",
        probe: {
            guard let bus = SystemSensors() else { return .unavailable("This Mac's controller cannot be read.") }
            guard (bus.read("FNum")?.number ?? 0) > 0 else { return .unavailable("This Mac is cooled without fans.") }
            return .ready
        }
    ) { FansModel(context: $0) }
}

extension FansModel: ForcequitterModule {
    public var headline: Headline {
        if let notice { return notice }
        let heat = heat.map { " Hottest core \(Int($0.rounded()))°." } ?? ""
        switch preset {
        case .system: return Headline(title: "macOS runs the fans.", detail: "The way Apple built it." + heat)
        case .cool: return Headline(title: "The fans start early.", detail: "Air from 50° on, everything from 90°." + heat)
        case .full: return Headline(title: "The fans give everything.", detail: "Until you say otherwise." + heat)
        case .custom: return Headline(title: "The fans hold \(Int((level * 100).rounded())) %.", detail: "More if the heat demands it." + heat)
        }
    }

    public var isSearchable: Bool { false }

    public var states: [ActiveState] {
        preset == .system ? [] : [ActiveState(id: "fans", symbol: "fanblades.fill", title: "Fans: \(preset.title)") { [weak self] in self?.choose(.system) }]
    }

    public func view() -> AnyView {
        AnyView(FansView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        FanPreset.allCases.filter { $0 != preset && $0 != .custom }.map { preset in
            Command(id: "fans.\(preset.rawValue)", title: preset == .system ? "Fans: back to macOS" : "Fans: \(preset.title.lowercased())", icon: .symbol("fanblades")) { [weak self] in
                self?.choose(preset)
            }
        }
    }
}

struct FansView: View {
    @Bindable var model: FansModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Choice(FanPreset.allCases.map { ($0, $0.title) }, selection: model.preset) { model.choose($0) }
                    .padding(.bottom, 2)
                if model.preset == .custom {
                    Card {
                        Fader(symbol: "fanblades", title: "Custom speed", text: "\(Int((model.level * 100).rounded())) %", value: $model.level) { model.setLevel() }
                    }
                }
                ForEach(Array(model.fans.enumerated()), id: \.offset) { index, fan in
                    Readout(title: model.fans.count == 1 ? "Fan" : "Fan \(index + 1)", value: "\(Int(fan.speed.rounded())) rpm") {
                        Meter(fan.maximum > fan.minimum ? (fan.speed - fan.minimum) / (fan.maximum - fan.minimum) : 0)
                        caption(detail(index, fan))
                    }
                }
                Readout(title: "Guard", value: model.heat.map { "\(Int($0.rounded())) °C" } ?? "–") {
                    Meter(((model.heat ?? 0) - 30) / (FanControl.limit - 30), tint: (model.heat ?? 0) >= 80 ? Theme.accent : Theme.signal)
                    caption("From 80° the heat sets the pace. At \(Int(FanControl.limit))° macOS takes over.")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func detail(_ index: Int, _ fan: Fan) -> String {
        let range = "\(Int(fan.minimum.rounded())) to \(Int(fan.maximum.rounded())) rpm"
        guard model.targets.indices.contains(index) else { return fan.speed < 1 ? "Off · \(range)" : range }
        return "Asked for \(Int(model.targets[index].rounded())) · \(range)"
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
    }
}
