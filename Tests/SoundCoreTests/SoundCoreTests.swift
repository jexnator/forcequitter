import CoreAudio
import Foundation
import Testing
@testable import SoundCore

struct SoundDeviceTests {
    @Test func aDeviceSaysWhatItIsAndWhetherItIsSilent() {
        let speakers = SoundDevice(id: 1, name: "Speakers", kind: .builtIn, volume: 0.6, isMuted: false, isDefault: true)
        #expect(!speakers.isSilent && speakers.canBeSilenced && speakers.symbol(.output) == "laptopcomputer" && speakers.kindTitle == "Built in")
        // Muted is silent whatever the volume says; without a mute, all the way down is.
        #expect(SoundDevice(id: 1, name: "Speakers", volume: 0.6, isMuted: true).isSilent)
        #expect(SoundDevice(id: 2, name: "Mic", kind: .usb, volume: 0).isSilent && !SoundDevice(id: 2, name: "Mic", kind: .usb, volume: 0.1).isSilent)
        // A display has neither: it is not silent, macOS just has no way to make it so.
        let display = SoundDevice(id: 3, name: "Display", kind: .display)
        #expect(!display.isSilent && !display.canBeSilenced && display.symbol(.output) == "display")
        #expect(SoundDevice(id: 4, name: "Buds", kind: .bluetooth).symbol(.output) == "headphones" && SoundDevice(id: 4, name: "Buds", kind: .bluetooth).symbol(.input) == "mic")
        #expect(SoundDevice(id: 5, name: "Loopback", kind: .virtual).symbol(.input) == "waveform" && SoundDevice(id: 6, name: "Phone", kind: .phone).symbol(.input) == "iphone")
    }

    @Test func theWayADeviceIsAttachedIsReadFromWhatCoreAudioCallsIt() {
        #expect(SystemSound.kind(kAudioDeviceTransportTypeBuiltIn) == .builtIn && SystemSound.kind(kAudioDeviceTransportTypeUSB) == .usb)
        #expect(SystemSound.kind(kAudioDeviceTransportTypeBluetoothLE) == .bluetooth && SystemSound.kind(kAudioDeviceTransportTypeHDMI) == .display)
        #expect(SystemSound.kind(kAudioDeviceTransportTypeDisplayPort) == .display && SystemSound.kind(kAudioDeviceTransportTypeAggregate) == .virtual)
        #expect(SystemSound.kind(kAudioDeviceTransportTypeAirPlay) == .airPlay && SystemSound.kind(kAudioDeviceTransportTypeContinuityCaptureWireless) == .phone)
        // A kind from a Mac newer than this code, or none at all, is simply another device.
        #expect(SystemSound.kind(0x7A7A7A7A) == .other && SystemSound.kind(nil) == .other)
    }
}

/// Microphones that can be plugged, unplugged and unmuted behind the back of the mute.
private final class Rack: SoundSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var into: [SoundDevice]
    private var changed: (@Sendable () -> Void)?
    private var watched: [Attention] = []

    init(_ microphones: [SoundDevice]) { into = microphones }

    var watches: [Attention] { lock.withLock { watched } }
    var isWatched: Bool { lock.withLock { changed != nil } }
    subscript(uid: String) -> SoundDevice? { lock.withLock { into.first { $0.uid == uid } } }

    /// Something outside changes the microphones, and Core Audio says so.
    func disturb(_ change: (inout [SoundDevice]) -> Void) {
        lock.withLock {
            change(&into)
            return changed
        }?()
    }

    func devices(_ direction: Direction) -> [SoundDevice] { direction == .input ? lock.withLock { into } : [] }
    func cameras() -> [Camera] { [] }
    func programs() -> [Program]? { [] }
    func choose(_ device: UInt32, for direction: Direction) -> Bool { false }
    func setVolume(_ volume: Double, of device: UInt32, _ direction: Direction) -> Bool { set(device) { $0.volume = volume } }
    func setMuted(_ isMuted: Bool, of device: UInt32, _ direction: Direction) -> Bool { set(device) { $0.isMuted = isMuted } }
    func watch(_ what: Attention, _ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        lock.withLock { changed = onChange; watched.append(what) }
        return { [self] in lock.withLock { changed = nil } }
    }

    private func set(_ device: UInt32, _ change: (inout SoundDevice) -> Void) -> Bool {
        lock.withLock { into.firstIndex { $0.id == device }.map { change(&into[$0]) } != nil }
    }
}

@MainActor
@Suite(.serialized)
struct MicMuteTests {
    private let builtIn = SoundDevice(id: 1, uid: "built-in", name: "Built-in Mic", kind: .builtIn, volume: 0.8, isMuted: false, isDefault: true)
    private let desk = SoundDevice(id: 2, uid: "desk", name: "Desk Mic", kind: .usb, volume: 0.6)
    private let phone = SoundDevice(id: 3, uid: "phone", name: "Phone Mic", kind: .phone)

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func everyMicrophoneIsMutedAndGivenBackTheWayItWas() {
        let rack = Rack([builtIn, desk, phone])
        var remembered: [String: Double] = [:]
        let mute = MicMute(rack) { remembered = $0 }
        mute.mute()
        // Also the one macOS does not listen through: an app may do so. One that has neither a
        // mute nor a level is left as it is.
        #expect(rack["built-in"]?.isMuted == true && rack["desk"]?.volume == 0 && rack["phone"] == phone)
        #expect(!mute.isKept && !rack.isWatched && remembered == ["built-in": 0.8, "desk": 0.6])
        // Muting what is muted changes nothing about what is remembered.
        mute.mute()
        #expect(remembered == ["built-in": 0.8, "desk": 0.6])
        mute.unmute()
        #expect(rack["built-in"] == builtIn && rack["desk"] == desk && remembered.isEmpty)
    }

    @Test func keptMutedWhateverUnmutesOneIsUndone() async {
        let rack = Rack([builtIn, desk]), mute = MicMute(rack)
        mute.keepMuted()
        mute.keepMuted()
        // It hears about microphones only: who plays what is none of its business.
        #expect(mute.isKept && rack.watches == [.microphones])
        rack.disturb { $0[0].isMuted = false }
        await settle { rack["built-in"]?.isMuted == true }
        rack.disturb { $0[1].volume = 0.9 }
        await settle { rack["desk"]?.volume == 0 }
        // A headset is plugged in and becomes the microphone.
        rack.disturb { $0.append(SoundDevice(id: 4, uid: "headset", name: "Headset", kind: .bluetooth, volume: 0.5, isMuted: false)) }
        await settle { rack["headset"]?.isMuted == true }
        #expect(rack["built-in"]?.isMuted == true && rack["desk"]?.volume == 0 && rack["headset"]?.isMuted == true)

        // Released, each is back where the user had it, not where the mute last found it.
        mute.release()
        #expect(!mute.isKept && !rack.isWatched && rack["desk"]?.volume == 0.6 && rack["built-in"]?.isMuted == false && rack["headset"]?.isMuted == false)
        rack.disturb { $0[0].isMuted = true }
        #expect(rack["built-in"]?.isMuted == true, "whoever mutes one from now on is left alone")
    }

    @Test func aMicrophoneThatWasLeftMutedIsStillGivenBack() {
        // Muted here before the Mac was restarted: what was remembered brings it back.
        var silent = desk
        silent.volume = 0
        var rack = Rack([builtIn, silent]), remembered: [String: Double] = [:]
        MicMute(rack, before: ["desk": 0.6]).unmute()
        #expect(rack["desk"]?.volume == 0.6)
        // One that is unplugged right now waits for its turn.
        rack = Rack([builtIn])
        MicMute(rack, before: ["desk": 0.6, "built-in": 0.8]) { remembered = $0 }.unmute()
        #expect(remembered == ["desk": 0.6])

        // Somebody wants to be heard: the one macOS listens through is on afterwards in any case,
        // also if something else had muted it. Giving back alone leaves it as it was found.
        var muted = builtIn
        muted.isMuted = true
        rack = Rack([muted, silent])
        MicMute(rack).release()
        #expect(rack["built-in"]?.isMuted == true)
        MicMute(rack).unmute()
        #expect(rack["built-in"]?.isMuted == false && rack["desk"]?.volume == 0)
        silent.isDefault = true
        rack = Rack([silent])
        MicMute(rack).unmute()
        #expect(rack["desk"]?.volume == 0.5)
        // One that was turned up meanwhile is not turned down again.
        rack = Rack([builtIn, desk])
        MicMute(rack, before: ["desk": 0.1]).unmute()
        #expect(rack["desk"]?.volume == 0.6)
    }
}

/// Reads the devices this Mac really has. Nothing is set, and nothing is listened to.
struct RealSoundTests {
    @Test func thisMacsDevicesAreReadWithoutAnyPermission() {
        let system = SystemSound()
        for direction in Direction.allCases {
            let devices = system.devices(direction)
            #expect(devices.filter(\.isDefault).count <= 1, "\(direction)")
            #expect(devices.allSatisfy { !$0.name.isEmpty && !$0.uid.isEmpty && ($0.volume ?? 0.5) >= 0 && ($0.volume ?? 0.5) <= 1 })
            #expect(Set(devices.map(\.id)).count == devices.count)
            // What only exists in software comes last.
            #expect(devices.map { $0.kind == .virtual ? 1 : 0 } == devices.map { $0.kind == .virtual ? 1 : 0 }.sorted())
        }
        #expect(system.cameras().allSatisfy { !$0.name.isEmpty })
        // Who plays and who listens is asked of Core Audio, which answers without any permission as well.
        #expect((system.programs() ?? []).allSatisfy { $0.pid > 0 && ($0.playing != nil || $0.listening != nil) })
        // A device that does not exist is not chosen, set or muted.
        #expect(!system.setVolume(0.5, of: 0xFFFF_FFF0, .output) && !system.setMuted(true, of: 0xFFFF_FFF0, .input))
    }

    @Test(arguments: [Attention.everything, .microphones]) func listeningForChangesStartsAndStopsCleanly(what: Attention) async {
        final class Count: @unchecked Sendable { let lock = NSLock(); var value = 0 }
        let count = Count(), stop = SystemSound().watch(what) { count.lock.withLock { count.value += 1 } }
        // The first word comes as soon as the listeners are in place, for whatever happened until then.
        for _ in 0..<200 where count.lock.withLock({ count.value }) == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(count.lock.withLock { count.value } > 0)
        stop()
        // Stopping twice is harmless.
        stop()
        try? await Task.sleep(for: .milliseconds(40))
    }
}
