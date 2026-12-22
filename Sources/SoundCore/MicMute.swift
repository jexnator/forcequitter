/// Silences the microphones of this Mac, and keeps them silent if it is told to.
///
/// All of them, and not only the one macOS listens through: an app may have picked another, and
/// whoever mutes the microphone means that nobody hears anything.
///
/// Kept silent, whatever turns one back on (an app, a key, the Sound settings, a headset that is
/// plugged in) is undone in the same moment, because Core Audio reports the change and this
/// answers it. Nothing is polled. It is not a physical switch: it holds against everything that
/// goes through macOS's own audio system, which is everything an ordinary app can do.
@MainActor
public final class MicMute {
    private let system: any SoundSystem
    private let remember: @MainActor ([String: Double]) -> Void
    private var stopWatching: (@Sendable () -> Void)?
    /// How loud each microphone was before it was silenced here, by the name it keeps for good.
    private var before: [String: Double] {
        didSet { if before != oldValue { remember(before) } }
    }

    public var isKept: Bool { stopWatching != nil }

    /// - Parameters:
    ///   - before: What was remembered the last time, so that a microphone that was left silent can
    ///     still be given back the way it was.
    ///   - remember: Told whenever that changes.
    public init(_ system: any SoundSystem, before: [String: Double] = [:], remember: @escaping @MainActor ([String: Double]) -> Void = { _ in }) {
        self.system = system
        self.before = before
        self.remember = remember
    }

    /// Silences every microphone that can be.
    public func mute() {
        for device in system.devices(.input) where device.canBeSilenced && !device.isSilent {
            // While they are kept silent, only the first look at one shows how the user had it set.
            if !isKept || before[device.uid] == nil { before[device.uid] = device.volume ?? 1 }
            if device.isMuted != nil {
                system.setMuted(true, of: device.id, .input)
            } else {
                system.setVolume(0, of: device.id, .input)
            }
        }
    }

    /// Silences them, and undoes whatever turns one back on.
    public func keepMuted() {
        guard !isKept else { return }
        mute()
        stopWatching = system.watch(.microphones) { [weak self] in
            Task { @MainActor in
                if let self, self.isKept { self.mute() }
            }
        }
    }

    /// Gives every microphone back the way it was found.
    public func release() {
        stopWatching?()
        stopWatching = nil
        var known = before
        for device in system.devices(.input) {
            guard let level = known.removeValue(forKey: device.uid), device.isSilent else { continue }
            open(device, to: level)
        }
        // One that is unplugged right now gets its turn when it is back.
        before = known
    }

    /// Somebody wants to be heard: the microphone macOS listens through is turned on in any case,
    /// also if it was silent before.
    public func unmute() {
        release()
        if let main = system.devices(.input).first(where: \.isDefault), main.isSilent { open(main, to: 0.5) }
    }

    private func open(_ device: SoundDevice, to level: Double) {
        if device.isMuted != nil {
            system.setMuted(false, of: device.id, .input)
        } else {
            system.setVolume(level, of: device.id, .input)
        }
    }
}
