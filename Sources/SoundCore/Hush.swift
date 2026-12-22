import DisplaysCore
import Hardware

/// Everything this Mac plays and hears, silenced in one go and remembered, so that it can be given
/// back the way it was.
///
/// All devices, and not only the two macOS uses right now: an app may have picked others, and
/// whoever wants silence means that nothing is heard, in this room or at the other end of a call.
public struct Hush: Codable, Equatable, Sendable {
    /// How loud each device was before, by the name it keeps for good. Only what was silenced here.
    public private(set) var outputs: [String: Double]
    public private(set) var inputs: [String: Double]
    /// The same for a display the sound goes to, by the name of its device: macOS cannot set the
    /// volume of one, the display itself can.
    public var displays: [String: Double]

    public init(outputs: [String: Double] = [:], inputs: [String: Double] = [:], displays: [String: Double] = [:]) {
        self.outputs = outputs
        self.inputs = inputs
        self.displays = displays
    }

    /// Nothing was silenced here: it was silent before.
    public var isEmpty: Bool { outputs.isEmpty && inputs.isEmpty && displays.isEmpty }

    /// Silences everything that can be. What was silenced before stays on record.
    public mutating func silence(_ system: any SoundSystem) {
        for device in system.devices(.output) where system.silence(device, .output) { outputs[device.uid] = device.volume ?? 1 }
        for device in system.devices(.input) where system.silence(device, .input) { inputs[device.uid] = device.volume ?? 1 }
    }

    /// Turns down the display the sound goes to, if only the display can do that itself. Takes it a
    /// moment to answer.
    /// - Returns: The name of its device and how loud it was, for `displays`.
    public static func turnDownDisplay(_ system: any SoundSystem, _ display: DisplaySound) async -> (name: String, level: Double)? {
        guard let device = system.devices(.output).first(where: \.isDefault), !device.canBeSilenced,
              let volume = await display.ask(device.name), volume.reading.current > 0 else { return nil }
        display.set(DisplaySound.Volume(display: volume.display, reading: volume.reading.at(0)))
        return (device.name, volume.reading.fraction)
    }

    /// Gives back what is still silent. Whatever was turned on again meanwhile is left as it is.
    public func giveBack(_ system: any SoundSystem) {
        for (direction, levels) in [(Direction.output, outputs), (.input, inputs)] {
            for device in system.devices(direction) where device.isSilent {
                if let level = levels[device.uid] { system.open(device, to: level, direction) }
            }
        }
    }

    /// The same for the displays, which take a moment to answer.
    public func turnUpDisplays(_ display: DisplaySound) async {
        for (name, level) in displays {
            guard let volume = await display.ask(name), volume.reading.current == 0 else { continue }
            display.set(DisplaySound.Volume(display: volume.display, reading: volume.reading.at(level)))
        }
    }

    /// Drops what is no longer silent: somebody has turned it on again, and what they do with it from
    /// here on is theirs. What is unplugged right now stays on record.
    public mutating func settle(_ system: any SoundSystem) {
        for device in system.devices(.output) where !device.isSilent { outputs[device.uid] = nil }
        for device in system.devices(.input) where !device.isSilent { inputs[device.uid] = nil }
    }
}

extension SoundSystem {
    /// Silences a device: with its mute, or by turning it all the way down where it has none.
    /// False if there was nothing to do, or no way to do it.
    @discardableResult
    func silence(_ device: SoundDevice, _ direction: Direction) -> Bool {
        guard device.canBeSilenced, !device.isSilent else { return false }
        return device.isMuted != nil ? setMuted(true, of: device.id, direction) : setVolume(0, of: device.id, direction)
    }

    /// Gives a silenced device its sound back.
    /// - Parameter level: How loud it was, for one that has no mute.
    func open(_ device: SoundDevice, to level: Double, _ direction: Direction) {
        if device.isMuted != nil {
            setMuted(false, of: device.id, direction)
        } else {
            setVolume(level, of: device.id, direction)
        }
    }
}
