import FansCore
import Hardware
import ModuleKit
import SwiftUI

/// Fan speeds: macOS's own control, three presets and a slider for each fan, with a guard that is
/// not a setting.
public enum FansModule {
    public static let manifest = ModuleManifest(
        id: "fans", title: "Fans", symbol: "fanblades",
        summary: "Quiet, cool, full or a speed of your own, guarded",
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
        // Told apart from the preset, so that nobody wonders why "Quiet" is loud.
        if preset != .system, preset != .full, report?.isGuarding == true {
            return Headline(title: "The heat sets the pace.", detail: "More air than “\(preset.title)” asks for, until it has cooled down.")
        }
        return switch (preset, holder) {
        case (.system, .boost): Headline(title: "The boost has the fans.", detail: "They run ahead of the heat for as long as it lasts.")
        case (.system, .stranger): Headline(title: "Another app has the fans.", detail: "Neither macOS nor Forcequitter decides on their speed.")
        case (.system, nil): Headline(title: "macOS runs the fans.", detail: "The way Apple built it.")
        case (.quiet, _): Headline(title: "The fans keep quiet.", detail: "As slow as they turn, for as long as the heat allows it.")
        case (.cool, _): Headline(title: "The fans start early.", detail: "Air from 50° on, everything from 90°.")
        case (.full, _): Headline(title: "The fans give everything.", detail: "Until you say otherwise.")
        case (.own, _): Headline(title: "The fans turn as you set them.", detail: "More air if the heat demands it.")
        }
    }

    public var isSearchable: Bool { false }

    public var states: [ActiveState] {
        preset == .system ? [] : [ActiveState(id: "fans", symbol: "fanblades.fill", title: "Fans: \(preset.title)") { [weak self] in self?.choose(.system) }]
    }

    public func view() -> AnyView {
        AnyView(FansView(model: self))
    }

    public var example: String? { context.host.root == .on ? "fans 40" : nil }

    public func commands(matching query: String) -> [Command] {
        // "fans 40" or "fans 40 %": a speed to set, read straight out of what was typed.
        let answer = Command.percent(after: "fans", in: query).map { percent in
            Command(id: "fans.set", title: "Set the fans to \(percent) %", detail: "Of what each can do", icon: .symbol("fanblades"), isAnswer: true) { [weak self] in
                self?.level(Double(percent) / 100)
            }
        }
        return (answer.map { [$0] } ?? []) + FanPreset.allCases.filter { $0 != preset }.map { preset in
            Command(id: "fans.\(preset.rawValue)", title: "Fans: " + (preset == .system ? "back to macOS" : preset == .own ? "the speeds you set" : preset.title.lowercased()),
                    icon: .symbol("fanblades")) { [weak self] in
                self?.choose(preset)
            }
        }
    }
}
