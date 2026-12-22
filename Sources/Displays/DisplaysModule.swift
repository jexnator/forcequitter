import DesignKit
import DisplaysCore
import Hardware
import ModuleKit
import SwiftUI

/// Brightness, contrast and volume of external displays, with the Mac's own keys if wanted.
public enum DisplaysModule {
    public static let manifest = ModuleManifest(
        id: "displays", title: "Displays", symbol: "sun.max",
        summary: "Brightness and volume of every display",
        probe: {
            // Without a way to the control channel every display still gets the shade.
            DisplayBuses.isAvailable ? .ready : .limited("No control channel on this Mac, displays are dimmed with a shade")
        }
    ) { DisplaysModel(context: $0) }
}

extension DisplaysModel: ForcequitterModule {
    public var headline: Headline {
        if isLooking { return Headline(title: greeting, detail: "Asking your displays what they can do.") }
        if keysNeedPermission {
            return Headline(title: greeting, detail: "The Mac keys need the Accessibility permission.",
                            offer: .init("Allow") { Permission.accessibility.request() })
        }
        let channel = monitors.filter { $0.reach == .channel }, shaded = monitors.filter { $0.reach == .shade }
        let detail = switch (channel.count, shaded.count) {
        case (0, 0): "Extra dim goes below what macOS allows."
        case (1, 0): "\(name(of: channel[0])) answers on its control channel."
        case (_, 0): "\(channel.count) displays answer on their control channel."
        case (0, 1): "\(name(of: shaded[0])) has no control channel. A shade dims it."
        case (0, _): "\(shaded.count) displays have no control channel. A shade dims them."
        default: "\(channel.count) of \(channel.count + shaded.count) external displays answer on their control channel."
        }
        return Headline(title: greeting, detail: detail)
    }

    public var isSearchable: Bool { false }

    /// Every shade is something Forcequitter is doing to the picture right now.
    public var states: [ActiveState] {
        monitors.compactMap { monitor in
            guard let amount = shades[monitor.id] else { return nil }
            return ActiveState(id: "displays.shade.\(monitor.id)", symbol: "moon.fill",
                               title: "\(name(of: monitor)) dimmed \(Int((amount * 100).rounded())) %") { [weak self] in
                self?.setShade(0, of: monitor)
            }
        }
    }

    public func view() -> AnyView {
        AnyView(DisplaysView(model: self))
    }

    public var example: String? { monitors.contains { $0.reach == .channel } ? "brightness 40" : nil }

    public func commands(matching query: String) -> [Command] {
        var commands: [Command] = []
        // "bri 40" or "brightness 40 %": a value to set, read straight out of what was typed.
        if let percent = Self.brightness(in: query) {
            for monitor in monitors where monitor.reach == .channel {
                commands.append(Command(id: "displays.set.\(monitor.id)", title: "Set \(name(of: monitor)) to \(percent) %", detail: "Brightness",
                                        icon: .symbol("sun.max"), isAnswer: true) { [weak self] in
                    self?.set(.brightness, of: monitor, to: Double(percent) / 100)
                })
            }
        }
        for monitor in monitors where monitor.reach != .native {
            commands.append(Command(id: "displays.up.\(monitor.id)", title: "Brighter: \(name(of: monitor))", icon: .symbol("sun.max")) { [weak self] in
                self?.step(monitor, up: true)
            })
            commands.append(Command(id: "displays.down.\(monitor.id)", title: "Darker: \(name(of: monitor))", icon: .symbol("sun.min")) { [weak self] in
                self?.step(monitor, up: false)
            })
        }
        if !shades.isEmpty {
            commands.append(Command(id: "displays.undim", title: "Stop dimming", icon: .symbol("moon")) { [weak self] in self?.stopDimming() })
        }
        commands.append(Command(id: "displays.keys", title: usesKeys ? "Give the brightness keys back to macOS" : "Use the Mac keys for external displays",
                                icon: .symbol("keyboard")) { [weak self] in self?.toggleKeys() })
        if usesKeys {
            commands.append(Command(id: "displays.together", title: movesTogether ? "Keys: one display at a time" : "Keys: all displays together",
                                    icon: .symbol("rectangle.on.rectangle")) { [weak self] in self?.toggleTogether() })
        }
        return commands
    }

    /// A brightness in percent, if the query asks for one: a number from 0 to 100 after a word
    /// that "brightness" starts with. A bare number says too little about what it is meant for.
    static func brightness(in query: String) -> Int? {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard words.count == 2 || (words.count == 3 && words[2] == "%"), words[0].count >= 2, "brightness".hasPrefix(words[0]),
              let value = Int(words[1].hasSuffix("%") ? String(words[1].dropLast()) : words[1]), (0...100).contains(value) else { return nil }
        return value
    }
}

/// One card per display, with what can be set on it, and the switch for the Mac's keys.
struct DisplaysView: View {
    let model: DisplaysModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(model.monitors) { monitor in DisplayCard(model: model, monitor: monitor) }
                ListRow(title: "Mac brightness and volume keys",
                        detail: model.keysNeedPermission ? "Needs the Accessibility permission" : "Act on the display under the pointer",
                        detailTint: model.keysNeedPermission ? Theme.accent : Theme.tertiary) {
                    SymbolIcon("keyboard")
                } trailing: {
                    Toggle("Mac brightness and volume keys", isOn: Binding(get: { model.usesKeys }, set: { _ in model.toggleKeys() }))
                        .toggleStyle(SwitchStyle())
                }
                if model.usesKeys {
                    ListRow(title: "All displays together", detail: model.movesTogether ? "Brightness and volume keys move every display" : "A key moves the display under the pointer") {
                        SymbolIcon("rectangle.on.rectangle")
                    } trailing: {
                        Toggle("All displays together", isOn: Binding(get: { model.movesTogether }, set: { _ in model.toggleTogether() }))
                            .toggleStyle(SwitchStyle())
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }
}

private struct DisplayCard: View {
    let model: DisplaysModel
    let monitor: Monitor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.name(of: monitor)).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1)
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Tag(tag).help(explanation)
            }
            if monitor.reach == .channel {
                ForEach(Control.allCases.filter { monitor.readings[$0] != nil }, id: \.self) { control in
                    let fraction = model.fraction(control, of: monitor)
                    Fader(symbol: control.symbol, title: control.title, text: "\(Int((fraction * 100).rounded())) %",
                          value: Binding(get: { fraction }, set: { model.set(control, of: monitor, to: $0) }))
                }
            }
            let shade = model.shade(of: monitor)
            // A display with a brightness of its own only needs the shade once that has reached zero.
            if monitor.reach != .channel || shade > 0 || monitor.readings[.brightness]?.current == 0 {
                Fader(symbol: "moon", title: monitor.reach == .shade ? "Dim" : "Extra dim", text: shade == 0 ? "Off" : "\(Int((shade * 100).rounded())) %",
                      value: Binding(get: { shade / Level.deepest }, set: { model.setShade($0 * Level.deepest, of: monitor, isFinal: false) }),
                      onEnd: model.commit)
            }
        }
        .padding(10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private var detail: String {
        let size = "\(monitor.screen.width) × \(monitor.screen.height)"
        switch monitor.reach {
        case .native: return "macOS sets the brightness"
        case .channel, .shade: return monitor.screen.isMain ? size + " · main display" : size
        }
    }

    private var tag: String {
        switch monitor.reach {
        case .native: "native"
        case .channel: "DDC"
        case .shade: "shade"
        }
    }

    private var explanation: String {
        switch monitor.reach {
        case .native: "macOS controls this display with its own keys and sliders."
        case .channel: "This display answers on its control channel (DDC/CI), so its own settings can be changed."
        case .shade: "This display does not answer on a control channel. It is dimmed by a shade over the picture."
        }
    }
}

private extension Control {
    var title: String {
        switch self {
        case .brightness: "Brightness"
        case .contrast: "Contrast"
        case .volume: "Volume"
        }
    }

    var symbol: String {
        switch self {
        case .brightness: "sun.max"
        case .contrast: "circle.lefthalf.filled"
        case .volume: "speaker.wave.2"
        }
    }
}
