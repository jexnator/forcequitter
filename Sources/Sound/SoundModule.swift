import DesignKit
import ModuleKit
import SoundCore
import SwiftUI

/// Sound: where it goes and how loud, who plays and who listens, and whether a camera is on.
public enum SoundModule {
    public static let manifest = ModuleManifest(
        id: "sound", title: "Sound", symbol: "speaker.wave.2",
        summary: "Where sound goes, who plays, who listens"
    ) { SoundModel(context: $0) }
}

extension SoundModel: ForcequitterModule {
    public var headline: Headline {
        if let notice { return notice }
        switch area {
        case .output:
            guard let device = chosen(.output) else { return Headline(title: "Nothing to play through.", detail: "No output device is connected.") }
            return Headline(title: "Sound goes to \(device.name).", detail: loudness(of: device))
        case .input:
            guard !inputs.isEmpty else { return Headline(title: "Nothing to listen through.", detail: "No microphone is connected.") }
            // An open microphone is an event, and is said as one, with who has it open.
            let ears = hearing
            if !ears.isEmpty {
                let through = inputs.filter { device in !device.isSilent && ears.contains { devices(of: $0, .input).contains { $0.id == device.id } } }.map(\.name)
                return Headline(title: "\(Self.list(ears)) \(ears.count == 1 ? "is" : "are") listening.", detail: "Through \(through.joined(separator: " and ")).", isAlert: true)
            }
            if !namesApps, let open = inputs.first(where: { $0.isInUse && !$0.isSilent }) {
                return Headline(title: "A microphone is open.", detail: "\(open.name). This macOS does not say for which app.", isAlert: true)
            }
            let main = chosen(.input).flatMap { $0.canBeSilenced ? nil : $0 }
            guard isMuted || !listening.isEmpty else {
                return Headline(title: "Nobody is listening.", detail: main == nil ? "Muted here, it is muted for every app." : "No app has a microphone open.")
            }
            // Muted would claim too much while the one macOS listens through cannot be.
            if let main { return Headline(title: "\(main.name) stays open.", detail: "macOS cannot mute it. The others are muted.") }
            return Headline(title: "The microphone is muted.",
                            detail: listening.isEmpty ? reach : "\(Self.list(listening)) \(listening.count == 1 ? "has it open and hears" : "have it open and hear") nothing.")
        case .camera:
            guard !cameras.isEmpty else { return Headline(title: "No camera.", detail: "None is connected to this Mac.") }
            guard cameras.contains(where: \.isInUse) else { return Headline(title: "The camera is off.", detail: "No app is using it.") }
            // macOS tells no app which one that is. It tells the user, and that is worth knowing.
            return Headline(title: "The camera is on.", detail: "Control Center in the menu bar names the app.", isAlert: true)
        }
    }

    /// "At 62 %.", "Paperboat is playing, at 62 %.", "Muted, while Paperboat plays."
    private func loudness(of device: SoundDevice) -> String {
        let through = playing.filter { devices(of: $0, .output).contains { $0.id == device.id } }
        if device.isSilent { return through.isEmpty ? "Muted." : "Muted, while \(Self.list(through)) \(through.count == 1 ? "plays" : "play")." }
        let level = device.volume.map { "at \(Self.percent($0))" }
        guard through.isEmpty else { return "\(Self.list(through)) \(through.count == 1 ? "is" : "are") playing" + (level.map { ", \($0)" } ?? "") + "." }
        return level.map { $0.prefix(1).uppercased() + $0.dropFirst() + "." } ?? "Nothing is playing."
    }

    /// "Huddle", "Huddle and Notes", "3 apps".
    static func list(_ apps: [SoundApp]) -> String {
        apps.count > 2 ? "\(apps.count) apps" : apps.map(\.name).joined(separator: " and ")
    }

    static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded())) %" }

    public var scopes: [Scope] {
        Area.allCases.map { Scope(id: $0.rawValue, title: $0.title) }
    }

    public var scope: Scope.ID {
        get { area.rawValue }
        set { area = Area(rawValue: newValue) ?? .output }
    }

    public var isSearchable: Bool { false }

    public var states: [ActiveState] {
        guard keepsMuted else { return [] }
        return [ActiveState(id: "sound.muted", symbol: "mic.slash.fill", title: "Microphone stays muted") { [weak self] in self?.setKeepsMuted(false) }]
    }

    public func view() -> AnyView {
        AnyView(SoundView(model: self))
    }

    public var example: String? { "volume 40" }

    public func commands(matching query: String) -> [Command] {
        var commands: [Command] = []
        // "volume 40": a value to set, read straight out of what was typed.
        if let percent = Command.percent(after: "volume", in: query) {
            commands.append(Command(id: "sound.volume", title: "Set the volume to \(percent) %", icon: .symbol("speaker.wave.2"), isAnswer: true) { [weak self] in
                self?.setVolume(toPercent: percent)
            })
        }
        commands += [
            Command(id: "sound.mute", title: "Mute or unmute the sound", icon: .symbol("speaker.slash")) { [weak self] in self?.toggleSound() },
            Command(id: "sound.microphone", title: "Mute or unmute the microphone", icon: .symbol("mic.slash")) { [weak self] in self?.toggleMicrophone() },
            Command(id: "sound.keep", title: keepsMuted ? "Turn the microphone on again" : "Keep the microphone muted", detail: keepsMuted ? nil : "Whatever unmutes it",
                    icon: .symbol(keepsMuted ? "mic" : "mic.slash")) { [weak self] in self.map { $0.setKeepsMuted(!$0.keepsMuted) } },
        ]
        // Only worth offering while somebody types: a list of every device would bury the rest.
        guard !query.isEmpty else { return commands }
        commands += outputs.filter { !$0.isDefault }.map { device in
            Command(id: "sound.output.\(device.id)", title: "Sound to \(device.name)", detail: device.kindTitle, icon: .symbol(device.symbol(.output))) { [weak self] in
                self?.choose(device, for: .output)
            }
        }
        commands += inputs.filter { !$0.isDefault }.map { device in
            Command(id: "sound.input.\(device.id)", title: "Listen through \(device.name)", detail: device.kindTitle, icon: .symbol("mic")) { [weak self] in
                self?.choose(device, for: .input)
            }
        }
        return commands
    }
}

struct SoundView: View {
    let model: SoundModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                switch model.area {
                case .output:
                    card(.output)
                    apps(model.playing, "Playing right now", .output)
                    others(.output)
                case .input:
                    card(.input)
                    if model.inputs.contains(where: \.canBeSilenced) {
                        let others = model.unmutable.map(\.name).joined(separator: ", ")
                        ListRow(title: "Keep it muted", detail: "Undoes whatever unmutes it, on " + (others.isEmpty ? "every microphone" : "all but \(others)"), detailLines: 2) {
                            SymbolIcon("mic.slash")
                        } trailing: {
                            Toggle("Keep it muted", isOn: Binding(get: { model.keepsMuted }, set: { model.setKeepsMuted($0) })).toggleStyle(SwitchStyle())
                        }
                    }
                    apps(model.listening, "Listening right now", .input)
                    others(.input)
                    privacy("Which apps may listen", "macOS keeps that list", .input)
                case .camera:
                    ForEach(model.cameras) { camera in
                        ListRow(title: camera.name, detail: camera.isInUse ? "On" : "Off", detailTint: camera.isInUse ? Theme.accent : Theme.tertiary) {
                            SymbolIcon("web.camera")
                        } trailing: {
                            EmptyView()
                        }
                    }
                    if model.cameras.isEmpty { EmptyState("No camera is connected.").padding(.vertical, 30) }
                    // Not proof, but most likely the same call.
                    if model.cameras.contains(where: \.isInUse) { apps(model.listening, "Listening at the same time", .input) }
                    privacy("Which apps may use it", "macOS has no switch, only this list", .camera)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    /// The device in use, with everything that can be set about it.
    @ViewBuilder private func card(_ direction: Direction) -> some View {
        if let device = model.chosen(direction) {
            let isMuted = direction == .output ? device.isSilent : model.isMuted
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 11) {
                        SymbolIcon(device.symbol(direction)).frame(width: 30, height: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1)
                            Text(state(device, direction)).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if direction == .output ? device.canBeSilenced : model.inputs.contains(where: \.canBeSilenced) {
                            PillButton(isMuted ? "Unmute" : "Mute") { direction == .output ? model.setSilent(!isMuted, device) : model.setMuted(!isMuted) }
                        }
                    }
                    if let volume = device.volume {
                        if direction == .output || !model.keepsMuted {
                            Fader(symbol: direction == .output ? "speaker.wave.2" : "mic", title: direction == .output ? "Volume" : "Input level",
                                  text: device.isMuted == true ? "Muted" : SoundModel.percent(volume),
                                  value: Binding(get: { volume }, set: { model.setVolume($0, of: device, direction) }))
                        }
                    } else {
                        Text(model.isAsking ? "Asking the display how loud it is." : direction == .output ? "Its volume is set on the device itself." : "Its level is set on the device itself.")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                    }
                }
            }
        } else {
            EmptyState(direction == .output ? "No output device is connected." : "No microphone is connected.").padding(.vertical, 30)
        }
    }

    /// Who plays or listens, with the way to each of them.
    @ViewBuilder private func apps(_ apps: [SoundApp], _ title: String, _ direction: Direction) -> some View {
        if !apps.isEmpty {
            SectionTitle(title)
            ForEach(apps) { app in
                ListRow(title: app.name, detail: detail(app, direction)) {
                    FileIcon(app.path)
                } trailing: {
                    if app.isApp { PillButton("Show") { model.show(app) } }
                }
            }
        }
    }

    /// Only what the page does not say already: a device other than the one on top, silence.
    private func detail(_ app: SoundApp, _ direction: Direction) -> String {
        let devices = model.devices(of: app, direction)
        let others = devices.filter { !$0.isDefault }.map(\.name)
        let parts: [String?] = [app.isApp ? nil : "Part of macOS or a tool", others.isEmpty ? nil : "Through \(others.joined(separator: " and "))",
                                direction == .input && !devices.isEmpty && devices.allSatisfy(\.isSilent) ? "Hears nothing" : nil]
        return parts.compactMap(\.self).joined(separator: " · ")
    }

    @ViewBuilder private func others(_ direction: Direction) -> some View {
        let others = model.devices(direction).filter { !$0.isDefault }
        if !others.isEmpty {
            SectionTitle(direction == .output ? "Play through another" : "Listen through another")
            ForEach(others) { device in
                ListRow(title: device.name, detail: state(device, direction)) {
                    SymbolIcon(device.symbol(direction))
                } trailing: {
                    PillButton("Use") { model.choose(device, for: direction) }
                }
            }
        }
    }

    /// How a device is attached, and how it stands.
    private func state(_ device: SoundDevice, _ direction: Direction) -> String {
        let parts: [String?] = [device.kindTitle, device.isSilent ? "muted" : nil, direction == .input && !device.canBeSilenced ? "cannot be muted" : nil,
                                model.isBusy(device, direction) ? (direction == .output ? "playing" : "open") : nil]
        return parts.compactMap(\.self).joined(separator: " · ")
    }

    private func privacy(_ title: String, _ detail: String, _ area: SoundModel.Area) -> some View {
        ListRow(title: title, detail: detail) {
            SymbolIcon("hand.raised")
        } trailing: {
            PillButton("Open") { model.openPrivacy(for: area) }
        }
    }
}
