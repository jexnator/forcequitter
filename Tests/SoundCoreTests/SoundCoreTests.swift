import CoreAudio
import Foundation
import Testing
@testable import SoundCore

struct SoundDeviceTests {
    @Test func aDeviceSaysWhatItIsAndWhetherItIsSilent() {
        let speakers = SoundDevice(id: 1, name: "Speakers", kind: .builtIn, volume: 0.6, isMuted: false, isDefault: true)
        #expect(!speakers.isSilent && speakers.symbol(.output) == "laptopcomputer" && speakers.kindTitle == "Built in")
        // Muted is silent whatever the volume says; without a mute, all the way down is.
        #expect(SoundDevice(id: 1, name: "Speakers", volume: 0.6, isMuted: true).isSilent)
        #expect(SoundDevice(id: 2, name: "Mic", kind: .usb, volume: 0).isSilent && !SoundDevice(id: 2, name: "Mic", kind: .usb, volume: 0.1).isSilent)
        // A display has neither: it is not silent, it is simply not ours to set.
        let display = SoundDevice(id: 3, name: "Display", kind: .display)
        #expect(!display.isSilent && display.volume == nil && display.symbol(.output) == "display")
        #expect(SoundDevice(id: 4, name: "Buds", kind: .bluetooth).symbol(.output) == "headphones" && SoundDevice(id: 4, name: "Buds", kind: .bluetooth).symbol(.input) == "mic")
        #expect(SoundDevice(id: 5, name: "Loopback", kind: .virtual).symbol(.input) == "waveform")
    }

    @Test func theWayADeviceIsAttachedIsReadFromWhatCoreAudioCallsIt() {
        #expect(SystemSound.kind(kAudioDeviceTransportTypeBuiltIn) == .builtIn && SystemSound.kind(kAudioDeviceTransportTypeUSB) == .usb)
        #expect(SystemSound.kind(kAudioDeviceTransportTypeBluetoothLE) == .bluetooth && SystemSound.kind(kAudioDeviceTransportTypeHDMI) == .display)
        #expect(SystemSound.kind(kAudioDeviceTransportTypeDisplayPort) == .display && SystemSound.kind(kAudioDeviceTransportTypeAggregate) == .virtual)
        #expect(SystemSound.kind(kAudioDeviceTransportTypeAirPlay) == .airPlay)
        // A kind from a Mac newer than this code, or none at all, is simply another device.
        #expect(SystemSound.kind(0x7A7A7A7A) == .other && SystemSound.kind(nil) == .other)
    }
}

/// Reads the devices this Mac really has. Nothing is set, and nothing is listened to.
struct RealSoundTests {
    @Test func thisMacsDevicesAreReadWithoutAnyPermission() {
        let system = SystemSound()
        for direction in Direction.allCases {
            let devices = system.devices(direction)
            #expect(devices.filter(\.isDefault).count <= 1, "\(direction)")
            #expect(devices.allSatisfy { !$0.name.isEmpty && ($0.volume ?? 0.5) >= 0 && ($0.volume ?? 0.5) <= 1 })
            #expect(Set(devices.map(\.id)).count == devices.count)
        }
        #expect(system.cameras().allSatisfy { !$0.name.isEmpty })
        // Who takes sound in is asked of Core Audio, which answers without any permission as well.
        #expect(system.listeners().allSatisfy { $0.pid > 0 })
        // A device that does not exist is not chosen, set or muted.
        #expect(!system.setVolume(0.5, of: 0xFFFF_FFF0, .output) && !system.setMuted(true, of: 0xFFFF_FFF0, .input))
    }

    @Test func listeningForChangesStartsAndStopsCleanly() async {
        let system = SystemSound()
        let stop = system.watch {}
        try? await Task.sleep(for: .milliseconds(80))
        stop()
        // Stopping twice is harmless.
        stop()
        try? await Task.sleep(for: .milliseconds(40))
    }
}
