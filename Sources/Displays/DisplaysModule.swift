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
        func headline(_ detail: String, offer: Headline.Offer? = nil) -> Headline { Headline(title: greeting, detail: detail, offer: offer) }
        if isLooking { return headline("Asking your displays what they can do.") }
        if keysNeedPermission { return headline("The Mac keys need the Accessibility permission.", offer: .init("Allow") { Permission.accessibility.request() }) }
        if !externals.isEmpty, !usesKeys {
            return headline("The keys of your Mac can do this too.", offer: .init("Turn on") { [weak self] in self?.toggleKeys() })
        }
        // What the mark on the slider is about, which nobody would guess.
        return headline("Left of the mark it gets darker than \(externals.isEmpty ? "macOS allows" : "a display can by itself").")
    }

    public var isSearchable: Bool { false }

    /// Every shade is something Forcequitter is doing to the picture right now.
    public var states: [ActiveState] {
        monitors.compactMap { monitor in
            guard let amount = shades[monitor.id] else { return nil }
            return ActiveState(id: "displays.shade.\(monitor.id)", symbol: "moon.fill", title: "\(name(of: monitor)) dimmed \(Self.percent(amount))") { [weak self] in
                self?.setShade(0, of: monitor)
            }
        }
    }

    static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded())) %" }

    public func view() -> AnyView {
        AnyView(DisplaysView(model: self))
    }

    public var example: String? { monitors.contains { $0.readings[.brightness] != nil } ? "brightness 40" : nil }

    public func commands(matching query: String) -> [Command] {
        var commands: [Command] = []
        // "bri 40" or "brightness 40 %": a value to set, read straight out of what was typed.
        if let percent = Command.percent(after: "brightness", in: query) {
            let able = monitors.filter { $0.readings[.brightness] != nil }
            func answer(_ id: String, _ what: String, _ displays: [Monitor]) -> Command {
                Command(id: "displays.set.\(id)", title: "Set \(what) to \(percent) %", detail: "Brightness", icon: .symbol("sun.max"), isAnswer: true) { [weak self] in
                    self?.set(displays, to: Double(percent) / 100)
                }
            }
            if able.count > 1 { commands.append(answer("all", "all displays", able)) }
            commands += able.map { answer("\($0.id)", name(of: $0), [$0]) }
        }
        func steps(_ id: String, _ what: String, _ step: @escaping @MainActor (Bool) -> Void) {
            commands.append(Command(id: "displays.up.\(id)", title: "Brighter: \(what)", icon: .symbol("sun.max")) { step(true) })
            commands.append(Command(id: "displays.down.\(id)", title: "Darker: \(what)", icon: .symbol("sun.min")) { step(false) })
        }
        if monitors.count > 1 { steps("all", "all displays") { [weak self] up in self.map { $0.step($0.monitors, up: up) } } }
        // While they move together, one is all.
        if !movesTogether || monitors.count == 1 {
            for monitor in monitors { steps("\(monitor.id)", name(of: monitor)) { [weak self] up in self?.nudge(monitor, up: up) } }
        }
        if !shades.isEmpty {
            commands.append(Command(id: "displays.undim", title: "Stop dimming", icon: .symbol("moon")) { [weak self] in self?.stopDimming() })
        }
        guard !externals.isEmpty else { return commands }
        commands.append(Command(id: "displays.keys", title: usesKeys ? "Give the brightness keys back to macOS" : "Use the Mac keys for external displays",
                                icon: .symbol("keyboard")) { [weak self] in self?.toggleKeys() })
        if monitors.count > 1 {
            commands.append(Command(id: "displays.together", title: movesTogether ? "Move displays one at a time" : "Move all displays together",
                                    icon: .symbol("rectangle.on.rectangle")) { [weak self] in self?.toggleTogether() })
        }
        if canFollowBacklight {
            commands.append(Command(id: "displays.follow", title: followsBacklight ? "Stop following the built-in display" : "Follow the built-in display",
                                    icon: .symbol("sun.haze")) { [weak self] in self?.toggleFollowing() })
        }
        return commands
    }
}

/// One card per display with one slider from dark to bright, and what else moves it.
struct DisplaysView: View {
    let model: DisplaysModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(model.monitors) { monitor in DisplayCard(model: model, monitor: monitor) }
                if model.monitors.count > 1 {
                    row("rectangle.on.rectangle", "Move all displays together", "Any slider and any key moves every display", model.movesTogether) { model.toggleTogether() }
                }
                if !model.externals.isEmpty {
                    row("keyboard", "Brightness and volume keys",
                        model.keysNeedPermission ? "Need the Accessibility permission" : model.movesTogether ? "Move every display" : "Move the display under the pointer",
                        model.usesKeys, tint: model.keysNeedPermission ? Theme.accent : Theme.tertiary) { model.toggleKeys() }
                }
                if model.canFollowBacklight {
                    row("sun.haze", "Follow the built-in display", "The others go along with the room light", model.followsBacklight) { model.toggleFollowing() }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, _ isOn: Bool, tint: Color = Theme.tertiary, toggle: @escaping () -> Void) -> some View {
        ListRow(title: title, detail: detail, detailTint: tint) {
            SymbolIcon(symbol)
        } trailing: {
            Toggle(title, isOn: Binding(get: { isOn }, set: { _ in toggle() })).toggleStyle(SwitchStyle())
        }
    }
}

struct DisplayCard: View {
    let model: DisplaysModel
    let monitor: Monitor

    var body: some View {
        let level = model.level(of: monitor), name = model.name(of: monitor)
        let position = Binding(get: { level.position }, set: { model.move(monitor, to: $0) })
        Card {
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(Self.text(level)).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(Theme.primary).fixedSize()
                    }
                    if let remark { Text(remark).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).lineLimit(1) }
                }
                HStack(spacing: 8) {
                    sign("moon.fill", isOn: level.shade > 0)
                    Track(value: position, zero: level.brightness == nil ? 0 : Level.depth, onEnd: model.commit)
                    sign("sun.max.fill", isOn: false)
                }
                .keyTarget(.rounded(12), activate: {}, adjust: { model.nudge(monitor, up: $0 > 0) })
                .accessibilityRepresentation {
                    Slider(value: position) { Text("Brightness of \(name)") } onEditingChanged: { isEditing in if !isEditing { model.commit() } }
                }
                let others = [Control.contrast, .volume].filter { monitor.readings[$0] != nil }
                if !others.isEmpty {
                    HStack(spacing: 18) {
                        ForEach(others, id: \.self) { control in
                            let fraction = model.fraction(control, of: monitor)
                            Fader(symbol: control == .contrast ? "circle.lefthalf.filled" : "speaker.wave.2", title: control == .contrast ? "Contrast" : "Volume",
                                  text: DisplaysModel.percent(fraction), value: Binding(get: { fraction }, set: { model.set(control, of: monitor, to: $0) }))
                        }
                    }
                }
            }
        }
    }

    /// The two ends of the slider, so that it needs no title.
    private func sign(_ symbol: String, isOn: Bool) -> some View {
        Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(isOn ? Theme.accent : Theme.tertiary).frame(width: 14)
    }

    /// "70 %", or how far the shade has gone once it has taken over.
    private static func text(_ level: Level) -> String {
        guard level.brightness != nil else { return DisplaysModel.percent(1 - level.shade) }
        return level.shade > 0 ? "Dimmed \(DisplaysModel.percent(level.shade))" : DisplaysModel.percent(level.light)
    }

    /// Only what somebody would ask: which of two alike this is, and why there is no more to set.
    private var remark: String? {
        let place = Self.whereabouts(monitor, among: model.monitors.filter { model.name(of: $0) == model.name(of: monitor) })
        let parts = [place, monitor.reach == .shade ? "Takes no orders from a Mac, a shade dims it" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Where one of several displays of the same name stands.
    static func whereabouts(_ monitor: Monitor, among twins: [Monitor]) -> String? {
        let row = twins.sorted { $0.screen.x < $1.screen.x }
        guard row.count > 1, let index = row.firstIndex(where: { $0.id == monitor.id }) else { return nil }
        if index == 0 { return "On the left" }
        return index == row.count - 1 ? "On the right" : "In the middle"
    }
}
