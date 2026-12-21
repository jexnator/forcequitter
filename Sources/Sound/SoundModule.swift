import DesignKit
import ModuleKit
import SoundCore
import SwiftUI

/// Sound: which device plays and which one listens, how loud each is, and whether a microphone
/// or a camera is on right now.
public enum SoundModule {
    public static let manifest = ModuleManifest(
        id: "sound", title: "Sound", symbol: "speaker.wave.2",
        summary: "Output, microphone, camera and who listens"
    ) { SoundModel(context: $0) }
}

extension SoundModel: ForcequitterModule {
    public var headline: Headline {
        if let notice { return notice }
        switch area {
        case .output:
            guard let device = chosen(.output) else { return Headline(title: "Nothing to play through.", detail: "No output device is connected.") }
            let level = device.isSilent ? "Muted" : device.volume.map { "At \(Int(($0 * 100).rounded())) %" } ?? "Its volume is set on the device itself"
            return Headline(title: "Sound goes to \(device.name).", detail: level + (device.isInUse ? ", and something is playing." : "."))
        case .input:
            guard let device = chosen(.input) else { return Headline(title: "Nothing to listen through.", detail: "No microphone is connected.") }
            // An open microphone is an event, and is said as one, with who has it open.
            if !listening.isEmpty, !device.isSilent { return Headline(title: Self.who(listening), detail: "Through \(device.name).", isAlert: true) }
            return Headline(title: device.isSilent ? "The microphone is muted." : "Nobody is listening.",
                            detail: device.name + (listening.isEmpty ? "." : ", open in \(listening.count == 1 ? listening[0] : "\(listening.count) apps")."))
        case .camera:
            guard !cameras.isEmpty else { return Headline(title: "No camera.", detail: "None is connected to this Mac.") }
            if let live = cameras.first(where: \.isInUse) { return Headline(title: "The camera is on.", detail: "\(live.name) is in use by an app.", isAlert: true) }
            return Headline(title: "The camera is off.", detail: "No app is using it.")
        }
    }

    /// "Zoom is listening.", "Zoom and Teams are listening.", "3 apps are listening."
    static func who(_ names: [String]) -> String {
        switch names.count {
        case 1: "\(names[0]) is listening."
        case 2: "\(names[0]) and \(names[1]) are listening."
        default: "\(names.count) apps are listening."
        }
    }

    public var scopes: [Scope] {
        Area.allCases.map { Scope(id: $0.rawValue, title: $0.title) }
    }

    public var scope: Scope.ID {
        get { area.rawValue }
        set { area = Area(rawValue: newValue) ?? .output }
    }

    public var isSearchable: Bool { false }

    public func view() -> AnyView {
        AnyView(SoundView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        var commands = [
            Command(id: "sound.mute", title: "Mute or unmute the sound", icon: .symbol("speaker.slash")) { [weak self] in self?.toggleMute(.output) },
            Command(id: "sound.microphone", title: "Mute or unmute the microphone", icon: .symbol("mic.slash")) { [weak self] in self?.toggleMute(.input) },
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
            VStack(spacing: 8) {
                switch model.area {
                case .output: devices(.output)
                case .input:
                    devices(.input)
                    privacy("Which apps may listen", "macOS keeps that list", .input)
                case .camera:
                    ForEach(model.cameras) { camera in
                        ListRow(title: camera.name, detail: camera.isInUse ? "In use by an app" : "Off", detailTint: camera.isInUse ? Theme.accent : Theme.tertiary) {
                            SymbolIcon("web.camera")
                        } trailing: {
                            // The dot macOS lights next to the camera, in the signal colour.
                            if camera.isInUse { Circle().fill(Theme.signal).frame(width: 8, height: 8).padding(.trailing, 6).accessibilityLabel("In use") }
                        }
                    }
                    if model.cameras.isEmpty { EmptyState("No camera is connected.").padding(.vertical, 30) }
                    privacy("Which apps may use it", "macOS has no switch, only a list", .camera)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder private func devices(_ direction: Direction) -> some View {
        let devices = model.devices(direction)
        if devices.isEmpty {
            EmptyState(direction == .output ? "No output device is connected." : "No microphone is connected.").padding(.vertical, 30)
        }
        // The one that is in use first, with everything that can be set about it.
        ForEach(devices.filter(\.isDefault)) { device in
            Card {
                VStack(spacing: 10) {
                    HStack(spacing: 11) {
                        SymbolIcon(device.symbol(direction)).frame(width: 30, height: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1)
                            Text(state(device, direction)).font(.system(size: 11.5)).foregroundStyle(device.isInUse && direction == .input ? Theme.accent : Theme.tertiary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if device.isMuted != nil || device.volume != nil {
                            PillButton(device.isSilent ? "Unmute" : "Mute") { model.setSilent(!device.isSilent, device, direction) }
                        }
                    }
                    if let volume = device.volume {
                        Fader(symbol: direction == .output ? "speaker.wave.2" : "mic", title: direction == .output ? "Volume" : "Input level",
                              text: device.isMuted == true ? "Muted" : "\(Int((volume * 100).rounded())) %",
                              value: Binding(get: { volume }, set: { model.setVolume($0, of: device, direction) }))
                    } else {
                        // A display's own volume is reached over its control channel, which is the Displays module's.
                        Text(device.kind == .display ? "A display's volume is set under Displays." : direction == .output ? "Its volume is set on the device itself." : "Its level is set on the device itself.")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        let others = devices.filter { !$0.isDefault }
        if !others.isEmpty {
            SectionTitle(direction == .output ? "Play through another" : "Listen through another").frame(maxWidth: .infinity, alignment: .leading)
            ForEach(others) { device in
                ListRow(title: device.name, detail: state(device, direction)) {
                    SymbolIcon(device.symbol(direction))
                } trailing: {
                    PillButton("Use") { model.choose(device, for: direction) }
                }
            }
        }
    }

    /// How a device is attached, and whether something goes through it right now.
    private func state(_ device: SoundDevice, _ direction: Direction) -> String {
        guard device.isInUse else { return device.kindTitle }
        return device.kindTitle + (direction == .output ? " · playing" : " · open in \(model.listening.first ?? "an app")")
    }

    private func privacy(_ title: String, _ detail: String, _ area: SoundModel.Area) -> some View {
        ListRow(title: title, detail: detail) {
            SymbolIcon("hand.raised")
        } trailing: {
            PillButton("Open") { model.openPrivacy(for: area) }
        }
    }
}
