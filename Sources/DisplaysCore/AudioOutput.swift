import CoreAudio

/// What the module needs to know about where the sound goes.
public enum AudioOutput {
    /// Name of the default output device if the sound leaves over a display connection and macOS
    /// cannot set its volume, which is when the volume keys do nothing. Nil in every other case.
    public static func displayWithoutVolume() -> String? {
        guard let device = number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice),
              device != kAudioObjectUnknown,
              let transport = number(device, kAudioDevicePropertyTransportType),
              transport == kAudioDeviceTransportTypeDisplayPort || transport == kAudioDeviceTransportTypeHDMI else { return nil }
        var volume = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeOutput,
                                                mElement: kAudioObjectPropertyElementMain)
        var isSettable: DarwinBoolean = false
        if AudioObjectHasProperty(device, &volume), AudioObjectIsPropertySettable(device, &volume, &isSettable) == noErr, isSettable.boolValue {
            return nil
        }
        // CoreAudio hands over a retained string, which this variable then owns.
        var name = "" as CFString
        var address = address(kAudioObjectPropertyName), size = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0) }
        return status == noErr ? name as String : nil
    }

    /// Whether the device the sound goes to is muted right now. Nil if it cannot be muted.
    public static func isMuted() -> Bool? {
        guard let device = number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice), device != kAudioObjectUnknown else { return nil }
        var value: UInt32 = 0
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value != 0 : nil
    }

    private static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var value: UInt32 = 0
        var address = address(selector), size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}
