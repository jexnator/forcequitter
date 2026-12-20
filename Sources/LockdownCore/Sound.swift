import CoreAudio

/// Mutes what the Mac plays and what it hears, on the devices that are in use right now.
public enum Sound {
    public enum Side: Sendable {
        case output, input
    }

    /// False if the device in use has no mute to set, as some audio interfaces do not.
    @discardableResult
    public static func setMuted(_ isMuted: Bool, _ side: Side) -> Bool {
        var device = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var which = AudioObjectPropertyAddress(mSelector: side == .output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice,
                                               mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &which, 0, nil, &size, &device) == noErr, device != kAudioObjectUnknown else { return false }
        var mute = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: side == .output ? kAudioDevicePropertyScopeOutput : kAudioDevicePropertyScopeInput,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &mute) else { return false }
        var value: UInt32 = isMuted ? 1 : 0
        return AudioObjectSetPropertyData(device, &mute, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}
