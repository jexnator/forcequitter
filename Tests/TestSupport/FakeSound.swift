import DisplaysCore
import Foundation
import Hardware
import SoundCore

/// Sound devices that exist only here. They can be plugged in, pulled out and turned on behind
/// the back of whoever has set them.
public final class FakeSound: SoundSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Direction: [SoundDevice]]
    private var lenses: [Camera]
    private var running: [Program]? = []
    private var listeners: [Int: @Sendable () -> Void] = [:]
    private var watched: [Attention] = []
    /// Devices that refuse to become the default.
    public var stubborn: Set<UInt32> = []

    public init(outputs: [SoundDevice] = [], inputs: [SoundDevice] = [], cameras: [Camera] = []) {
        all = [.output: outputs, .input: inputs]
        lenses = cameras
    }

    /// What was asked to be watched so far, in order.
    public var watches: [Attention] { lock.withLock { watched } }
    public var listenerCount: Int { lock.withLock { listeners.count } }
    /// The devices that are silent, by the name they keep.
    public var silent: [String] { Direction.allCases.flatMap { devices($0) }.filter(\.isSilent).map(\.uid) }
    public subscript(uid: String) -> SoundDevice? { Direction.allCases.flatMap { devices($0) }.first { $0.uid == uid } }

    public func devices(_ direction: Direction) -> [SoundDevice] { lock.withLock { all[direction] ?? [] } }
    public func cameras() -> [Camera] { lock.withLock { lenses } }
    public func programs() -> [Program]? { lock.withLock { running } }

    public func choose(_ device: UInt32, for direction: Direction) -> Bool {
        guard !stubborn.contains(device), devices(direction).contains(where: { $0.id == device }) else { return false }
        lock.withLock { for index in all[direction, default: []].indices { all[direction]![index].isDefault = all[direction]![index].id == device } }
        return true
    }

    public func setVolume(_ volume: Double, of device: UInt32, _ direction: Direction) -> Bool {
        change(device, direction) { device in
            guard device.volume != nil else { return false }
            device.volume = volume
            return true
        }
    }

    public func setMuted(_ isMuted: Bool, of device: UInt32, _ direction: Direction) -> Bool {
        change(device, direction) { device in
            guard device.isMuted != nil else { return false }
            device.isMuted = isMuted
            return true
        }
    }

    public func watch(_ what: Attention, _ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let number = lock.withLock { watched.append(what); listeners[watched.count] = onChange; return watched.count }
        // As Core Audio does: the first word comes once the listeners are in place.
        onChange()
        return { [self] in lock.withLock { listeners[number] = nil } }
    }

    /// Something happens outside of the app, and Core Audio says so.
    public func happen(out change: ((inout [SoundDevice]) -> Void)? = nil, into other: ((inout [SoundDevice]) -> Void)? = nil,
                       programs: [Program]?? = nil, isCameraOn: Bool? = nil) {
        lock.withLock {
            change?(&all[.output, default: []])
            other?(&all[.input, default: []])
            if let programs { running = programs }
            if let isCameraOn { lenses[0].isInUse = isCameraOn }
            return Array(listeners.values)
        }.forEach { $0() }
    }

    private func change(_ device: UInt32, _ direction: Direction, _ work: (inout SoundDevice) -> Bool) -> Bool {
        lock.withLock {
            guard let index = all[direction]?.firstIndex(where: { $0.id == device }) else { return false }
            return work(&all[direction]![index])
        }
    }
}

/// A display with a volume of its own, which takes its time to say so.
public final class FakeDisplaySound: @unchecked Sendable {
    private let lock = NSLock()
    private let device: String
    private var value: Reading?
    private var asked = 0
    private var gate: CheckedContinuation<Void, Never>?
    public var isSlow = false

    /// - Parameters:
    ///   - volume: Of fifty. Nil for one that does not answer.
    ///   - device: The name of its sound device.
    public init(_ volume: Int?, device: String = "Wide Display") {
        value = volume.map { Reading(current: $0, maximum: 50) }
        self.device = device
    }

    public var volume: Int? { lock.withLock { value?.current } }
    public var questions: Int { lock.withLock { asked } }
    public func turn(to volume: Int) { lock.withLock { value = Reading(current: volume, maximum: 50) } }

    public var sound: DisplaySound {
        DisplaySound(ask: { [self] name in
            guard name == device else { return nil }
            let answer = lock.withLock { asked += 1; return value }
            if isSlow { await withCheckedContinuation { gate in lock.withLock { self.gate = gate } } }
            return answer.map { .init(display: 77, reading: $0) }
        }, set: { [self] volume in lock.withLock { value = volume.reading } })
    }

    public func answer() async {
        while lock.withLock({ gate == nil }) { try? await Task.sleep(for: .milliseconds(2)) }
        lock.withLock { (gate, gate = nil).0 }?.resume()
    }
}
