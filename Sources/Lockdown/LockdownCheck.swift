import ForcequitterKit
import Hardware
import LockdownCore
import ModuleKit
import SoundCore
import ToolsCore

/// What each step of a lockdown would find on this very Mac: `Forcequitter --check-lockdown`.
/// Only looks: nothing is locked, muted, ejected or cut. Names nothing, only counts.
public enum LockdownCheck {
    public static func report() -> String {
        let system = SystemSound(), radio = Radio()
        let devices = Direction.allCases.map { direction in
            let all = system.devices(direction)
            return "\(all.filter(\.canBeSilenced).count) of \(all.count) \(direction == .output ? "outputs" : "microphones")"
        }
        let volumes = Volume.removable()
        var lines = [
            "Screen: \(ScreenLock.isAvailable ? "locks at once" : "locks by putting the display to sleep"), \(ScreenLock.isLocked ? "locked" : "open") right now.",
            "Sound: \(devices.joined(separator: " and ")) can be silenced.",
            "Volumes: \(volumes.count) would be ejected, \(volumes.filter { !$0.users().isEmpty }.count) of them in use.",
            "Wi-Fi: \(radio.isOn.map { $0 ? "on" : "off" } ?? "none").",
            "Bluetooth: \(Bluetooth.isOn.map { $0 ? "on" : "off" } ?? "out of reach")\(Keyboards.needBluetooth ? ", stays on for the keyboard" : "").",
        ]
        switch RootAccess.send(LockdownCall.report) {
        case .success(let report): lines.append("Network block: \(report.shield.isUp ? "up" : "down"), as the helper sees it.")
        case .failure(let failure): lines.append("Network block: out of reach, \(failure.rawValue).")
        }
        return lines.joined(separator: "\n")
    }
}
