import CoreAudio
import Foundation

/// The microphones of this Mac, as far as the lock needs to know them.
@MainActor
public protocol Microphones: AnyObject {
    /// What a microphone was set to before it was silenced.
    associatedtype Saved
    /// The device sound is recorded from right now.
    var current: UInt32? { get }
    func isSilent(_ device: UInt32) -> Bool
    /// Mutes the device, or turns its level to zero if it has no mute. Returns what it was set to.
    func silence(_ device: UInt32) -> Saved?
    func restore(_ device: UInt32, to saved: Saved)
    /// Calls back whenever another device becomes the current one or the current one is changed.
    /// Returns a closure that ends the watch.
    func watch(_ onChange: @escaping @MainActor () -> Void) -> @MainActor () -> Void
}

/// Keeps the microphone silent at the level of the audio device. Whatever turns it back on (an
/// app, a key, the Sound settings, plugging in a headset) is undone in the same moment, because
/// CoreAudio reports the change and the lock answers it. Nothing is polled.
///
/// This is not a physical switch: it holds against everything that goes through macOS's own
/// audio system, which is everything an ordinary app can do.
@MainActor
public final class MicLock<Devices: Microphones> {
    private let devices: Devices
    private var saved: [UInt32: Devices.Saved] = [:]
    private var endWatch: (@MainActor () -> Void)?

    public var isOn: Bool { endWatch != nil }

    public init(_ devices: Devices) {
        self.devices = devices
    }

    public func engage() {
        guard !isOn else { return }
        endWatch = devices.watch { [weak self] in self?.enforce() }
        enforce()
    }

    /// Gives every microphone back the way it was found.
    public func release() {
        endWatch?()
        endWatch = nil
        for (device, state) in saved { devices.restore(device, to: state) }
        saved.removeAll()
    }

    private func enforce() {
        guard isOn, let device = devices.current, !devices.isSilent(device) else { return }
        let before = devices.silence(device)
        // Only the first look at a device shows how the user had it set.
        if saved[device] == nil, let before { saved[device] = before }
    }
}

/// The real microphones, through CoreAudio.
@MainActor
public final class SystemMicrophones: Microphones {
    public struct Saved: Sendable {
        var isMuted: Bool?
        var levels: [UInt32: Float32] = [:]
    }

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    /// Main element first, then the two channels a microphone can have.
    private static let elements: [UInt32] = [kAudioObjectPropertyElementMain, 1, 2]

    public init() {}

    public var current: UInt32? {
        var device = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = Self.address(kAudioHardwarePropertyDefaultInputDevice, scope: kAudioObjectPropertyScopeGlobal)
        guard AudioObjectGetPropertyData(Self.system, &address, 0, nil, &size, &device) == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }

    public func isSilent(_ device: UInt32) -> Bool {
        if let isMuted = mute(of: device) { return isMuted }
        let levels = Self.elements.compactMap { level(of: device, element: $0) }
        // A device with neither a mute nor a level cannot be silenced, and is not worth trying again.
        return levels.allSatisfy { $0 == 0 }
    }

    public func silence(_ device: UInt32) -> Saved? {
        var saved = Saved()
        if let isMuted = mute(of: device), set(kAudioDevicePropertyMute, of: device, element: kAudioObjectPropertyElementMain, to: UInt32(1)) {
            saved.isMuted = isMuted
            return saved
        }
        for element in Self.elements {
            guard let level = level(of: device, element: element), set(kAudioDevicePropertyVolumeScalar, of: device, element: element, to: Float32(0)) else { continue }
            saved.levels[element] = level
        }
        return saved.levels.isEmpty ? nil : saved
    }

    public func restore(_ device: UInt32, to saved: Saved) {
        if let isMuted = saved.isMuted { _ = set(kAudioDevicePropertyMute, of: device, element: kAudioObjectPropertyElementMain, to: UInt32(isMuted ? 1 : 0)) }
        for (element, level) in saved.levels { _ = set(kAudioDevicePropertyVolumeScalar, of: device, element: element, to: level) }
    }

    public func watch(_ onChange: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let watcher = Watcher(onChange: onChange)
        watcher.start(current)
        return { watcher.stop() }
    }

    private func mute(of device: UInt32) -> Bool? {
        var address = Self.address(kAudioDevicePropertyMute)
        var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(device, &address), AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private func level(of device: UInt32, element: UInt32) -> Float32? {
        var address = Self.address(kAudioDevicePropertyVolumeScalar, element: element)
        var value: Float32 = 0, size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectHasProperty(device, &address), AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func set<Value>(_ selector: AudioObjectPropertySelector, of device: UInt32, element: UInt32, to value: Value) -> Bool {
        var address = Self.address(selector, element: element)
        var isSettable: DarwinBoolean = false
        guard AudioObjectHasProperty(device, &address), AudioObjectIsPropertySettable(device, &address, &isSettable) == noErr, isSettable.boolValue else { return false }
        return withUnsafePointer(to: value) { AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Value>.size), $0) == noErr }
    }

    fileprivate static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeInput,
                                    element: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    /// Listens to CoreAudio: for another default microphone, and for changes to the current one.
    @MainActor
    private final class Watcher {
        private let onChange: @MainActor () -> Void
        private var device: UInt32?
        private var isActive = true
        private lazy var block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // CoreAudio calls on the queue given at registration, which is the main queue.
            MainActor.assumeIsolated { self?.changed() }
        }

        init(onChange: @escaping @MainActor () -> Void) {
            self.onChange = onChange
        }

        func start(_ device: UInt32?) {
            var address = SystemMicrophones.address(kAudioHardwarePropertyDefaultInputDevice, scope: kAudioObjectPropertyScopeGlobal)
            AudioObjectAddPropertyListenerBlock(SystemMicrophones.system, &address, .main, block)
            attach(to: device)
        }

        func stop() {
            isActive = false
            var address = SystemMicrophones.address(kAudioHardwarePropertyDefaultInputDevice, scope: kAudioObjectPropertyScopeGlobal)
            AudioObjectRemovePropertyListenerBlock(SystemMicrophones.system, &address, .main, block)
            attach(to: nil)
        }

        private func changed() {
            guard isActive else { return }
            // The default microphone may be another one now: follow it.
            var current = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
            var address = SystemMicrophones.address(kAudioHardwarePropertyDefaultInputDevice, scope: kAudioObjectPropertyScopeGlobal)
            if AudioObjectGetPropertyData(SystemMicrophones.system, &address, 0, nil, &size, &current) == noErr, current != device {
                attach(to: current == kAudioObjectUnknown ? nil : current)
            }
            onChange()
        }

        private func attach(to next: UInt32?) {
            for (target, add) in [(device, false), (next, true)] {
                guard let target else { continue }
                for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
                    for element in SystemMicrophones.elements {
                        var address = SystemMicrophones.address(selector, element: element)
                        guard AudioObjectHasProperty(target, &address) else { continue }
                        if add {
                            AudioObjectAddPropertyListenerBlock(target, &address, .main, block)
                        } else {
                            AudioObjectRemovePropertyListenerBlock(target, &address, .main, block)
                        }
                    }
                }
            }
            device = next
        }
    }
}
