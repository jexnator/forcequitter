import CoreAudio
import CoreMediaIO
import Foundation

/// The real devices, through Core Audio and Core Media I/O. Reading them and setting volume,
/// mute and the default device takes no permission: none of it listens to or looks through
/// anything.
public struct SystemSound: SoundSystem {
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    /// A device has one volume for all of itself, or one per channel. The first that exists counts.
    private static let elements: [UInt32] = [kAudioObjectPropertyElementMain, 1, 2]

    public init() {}

    // MARK: Reading

    public func devices(_ direction: Direction) -> [SoundDevice] {
        let scope = Self.scope(direction)
        let chosen: UInt32? = Self.value(of: Self.system, direction == .output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice)
        return Self.all().compactMap { id -> SoundDevice? in
            // Only what has a stream in this direction is a device for it.
            guard Self.size(of: id, kAudioDevicePropertyStreams, scope) > 0, let name = Self.name(of: id) else { return nil }
            let levels = Self.elements.compactMap { element -> Float32? in
                Self.isSettable(id, kAudioDevicePropertyVolumeScalar, scope, element) ? Self.value(of: id, kAudioDevicePropertyVolumeScalar, scope, element) : nil
            }
            // The main volume alone where there is one, else the middle of the channels.
            let volume: Double? = levels.isEmpty ? nil : Self.isSettable(id, kAudioDevicePropertyVolumeScalar, scope, kAudioObjectPropertyElementMain)
                ? Double(levels[0]) : Double(levels.reduce(0, +)) / Double(levels.count)
            let mute: UInt32? = Self.isSettable(id, kAudioDevicePropertyMute, scope) ? Self.value(of: id, kAudioDevicePropertyMute, scope) : nil
            let running: UInt32? = Self.value(of: id, kAudioDevicePropertyDeviceIsRunningSomewhere)
            return SoundDevice(id: id, name: name, kind: Self.kind(Self.value(of: id, kAudioDevicePropertyTransportType)), volume: volume.map { min(max($0, 0), 1) },
                               isMuted: mute.map { $0 != 0 }, isDefault: id == chosen, isInUse: running == 1)
        }
    }

    public func cameras() -> [Camera] {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size), used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &ids) == noErr else { return [] }
        return ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size).compactMap { id in
            // Core Media I/O hands over a string that is the caller's to release.
            var name: Unmanaged<CFString>?, taken: UInt32 = 0
            address.mSelector = CMIOObjectPropertySelector(kCMIOObjectPropertyName)
            guard CMIOObjectGetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &taken, &name) == noErr,
                  let title = name?.takeRetainedValue() else { return nil }
            var running: UInt32 = 0
            address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
            let hasState = CMIOObjectGetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &taken, &running) == noErr
            return Camera(id: id, name: title as String, isInUse: hasState && running != 0)
        }
    }

    public func listeners() -> [Listener] {
        var address = Self.address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(Self.system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(Self.system, &address, 0, nil, &size, &processes) == noErr else { return [] }
        return processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).compactMap { process in
            let isListening: UInt32? = Self.value(of: process, kAudioProcessPropertyIsRunningInput)
            guard isListening == 1, let pid: Int32 = Self.value(of: process, kAudioProcessPropertyPID) else { return nil }
            return Listener(pid: pid, bundle: Self.text(of: process, kAudioProcessPropertyBundleID) ?? "")
        }
    }

    // MARK: Setting

    public func choose(_ device: UInt32, for direction: Direction) -> Bool {
        var id = device
        var address = Self.address(direction == .output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice)
        return AudioObjectSetPropertyData(Self.system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id) == noErr
    }

    public func setVolume(_ volume: Double, of device: UInt32, _ direction: Direction) -> Bool {
        let scope = Self.scope(direction)
        var level = Float32(min(max(volume, 0), 1)), didSet = false
        for element in Self.elements where Self.isSettable(device, kAudioDevicePropertyVolumeScalar, scope, element) {
            var address = Self.address(kAudioDevicePropertyVolumeScalar, scope, element)
            didSet = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &level) == noErr || didSet
            // One volume for the whole device says it all; the channels follow by themselves.
            if element == kAudioObjectPropertyElementMain, didSet { break }
        }
        return didSet
    }

    public func setMuted(_ isMuted: Bool, of device: UInt32, _ direction: Direction) -> Bool {
        let scope = Self.scope(direction)
        guard Self.isSettable(device, kAudioDevicePropertyMute, scope) else { return false }
        var value: UInt32 = isMuted ? 1 : 0
        var address = Self.address(kAudioDevicePropertyMute, scope)
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    // MARK: Watching

    public func watch(_ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let watcher = Watcher(onChange: onChange)
        watcher.start()
        return { watcher.stop() }
    }

    /// Listens to the system for devices that come and go, and to every device for what changes
    /// about it. All of it arrives on one queue, where the list of listeners is kept as well.
    private final class Watcher: @unchecked Sendable {
        private let queue = DispatchQueue(label: "ch.jexnator.forcequitter.sound")
        private let onChange: @Sendable () -> Void
        private var ends: [() -> Void] = []
        private var perDevice: [() -> Void] = []

        init(onChange: @escaping @Sendable () -> Void) {
            self.onChange = onChange
        }

        func start() {
            queue.async { [self] in
                for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice,
                                 kAudioHardwarePropertyProcessObjectList] {
                    // A device came or went: the listeners on the devices are set anew.
                    ends.append(listen(SystemSound.system, SystemSound.address(selector)) { [weak self] in self?.attach() })
                }
                var cameras = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
                let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in self?.attach() }
                if CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &cameras, queue, block) == noErr {
                    ends.append { [queue] in
                        var address = cameras
                        CMIOObjectRemovePropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &address, queue, block)
                    }
                }
                attach(isFirst: true)
            }
        }

        func stop() {
            queue.async { [self] in
                (ends + perDevice).forEach { $0() }
                ends = []
                perDevice = []
            }
        }

        /// Listens to every device there is right now, and says that something changed.
        private func attach(isFirst: Bool = false) {
            perDevice.forEach { $0() }
            perDevice = []
            for device in SystemSound.all() {
                for scope in [kAudioDevicePropertyScopeOutput, kAudioDevicePropertyScopeInput] {
                    for element in SystemSound.elements {
                        perDevice.append(listen(device, SystemSound.address(kAudioDevicePropertyVolumeScalar, scope, element)) { [onChange] in onChange() })
                    }
                    perDevice.append(listen(device, SystemSound.address(kAudioDevicePropertyMute, scope)) { [onChange] in onChange() })
                }
                perDevice.append(listen(device, SystemSound.address(kAudioDevicePropertyDeviceIsRunningSomewhere)) { [onChange] in onChange() })
            }
            for camera in SystemSound().cameras() {
                var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                                        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
                let block: CMIOObjectPropertyListenerBlock = { [onChange] _, _ in onChange() }
                guard CMIOObjectAddPropertyListenerBlock(camera.id, &address, queue, block) == noErr else { continue }
                perDevice.append { [queue] in
                    var address = address
                    CMIOObjectRemovePropertyListenerBlock(camera.id, &address, queue, block)
                }
            }
            if !isFirst { onChange() }
        }

        /// Adds one listener and returns the way to take it off again. Nothing for a property
        /// the object does not have.
        private func listen(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ work: @escaping () -> Void) -> () -> Void {
            var address = address
            guard AudioObjectHasProperty(object, &address) else { return {} }
            let block: AudioObjectPropertyListenerBlock = { _, _ in work() }
            guard AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr else { return {} }
            return { [queue] in
                var address = address
                AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
            }
        }
    }

    // MARK: Core Audio, in small steps

    static func kind(_ transport: UInt32?) -> SoundDevice.Kind {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeHDMI: .display
        case kAudioDeviceTransportTypeAirPlay: .airPlay
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: .virtual
        default: .other
        }
    }

    fileprivate static func scope(_ direction: Direction) -> AudioObjectPropertyScope {
        direction == .output ? kAudioDevicePropertyScopeOutput : kAudioDevicePropertyScopeInput
    }

    fileprivate static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                    _ element: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    fileprivate static func all() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return Array(devices.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func size(of object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> UInt32 {
        var address = address(selector, scope), size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr ? size : 0
    }

    private static func isSettable(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope,
                                   _ element: UInt32 = kAudioObjectPropertyElementMain) -> Bool {
        var address = address(selector, scope, element), isSettable: DarwinBoolean = false
        return AudioObjectHasProperty(object, &address) && AudioObjectIsPropertySettable(object, &address, &isSettable) == noErr && isSettable.boolValue
    }

    /// A number of a fixed size: a level, a flag, an identifier. Nil if the object does not have it.
    private static func value<Value>(of object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                     _ element: UInt32 = kAudioObjectPropertyElementMain) -> Value? where Value: Numeric {
        var address = address(selector, scope, element), size = UInt32(MemoryLayout<Value>.size)
        var value: Value = 0
        guard AudioObjectHasProperty(object, &address) else { return nil }
        let status = withUnsafeMutableBytes(of: &value) { bytes in bytes.baseAddress.map { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) } ?? kAudioHardwareUnspecifiedError }
        return status == noErr ? value : nil
    }

    private static func name(of object: AudioObjectID) -> String? {
        text(of: object, kAudioObjectPropertyName)
    }

    /// A property that is text. Core Audio hands over a string that is the caller's to release.
    private static func text(of object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), text: Unmanaged<CFString>?
        guard AudioObjectHasProperty(object, &address), AudioObjectGetPropertyData(object, &address, 0, nil, &size, &text) == noErr else { return nil }
        return text?.takeRetainedValue() as String?
    }
}
