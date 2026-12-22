import Carbon.HIToolbox
import ForcequitterKit
import Foundation
import Hardware
import ModuleKit
import ToolsCore

/// What the tools have to work with on this very Mac: `Forcequitter --check-tools`. Keeps the Mac
/// awake for a moment to see that macOS takes note of it, and otherwise only looks. Names nothing,
/// only counts.
@MainActor
public enum ToolsCheck {
    public static func report() -> String {
        let awake = Awake()
        func isListed() -> Bool { (Tool.run("/usr/bin/pmset", ["-g", "assertions"]) ?? "").contains(Awake.reason) }
        let isHeld = awake.hold(display: false), isKnown = isListed()
        awake.release()

        let start = Date(), running = Companion.running(), took = Date().timeIntervalSince(start) * 1000
        let volumes = Volume.removable(), power = PowerSettings.current()
        let switches = power.sorted { $0.key.rawValue < $1.key.rawValue }.map { source, switches in
            "\(source.rawValue) \(switches.values.filter { $0 }.count) of \(switches.count)"
        }
        return [
            "Keep awake: \(isHeld ? "held" : "refused"), \(isKnown ? "listed" : "not listed") by macOS, \(isListed() ? "still there" : "gone") afterwards.",
            "Lid: \(Awake.hasLid ? "closing it sends this Mac to sleep" : "none").",
            "Can be waited for: \(running.count { !$0.isApp }) commands in terminals and \(running.count(where: \.isApp)) apps, found in \(took.formatted(.number.precision(.fractionLength(1)))) ms.",
            "Clean mode: \(Permission.accessibility.isGranted ? "may take the keys" : "needs Accessibility")\(IsSecureEventInputEnabled() ? ", a password field has them right now" : "").",
            "Volumes: \(volumes.count) to eject, \(volumes.count { !$0.users().isEmpty }) in use.",
            "Wakes in its sleep: \(power.isQuiet ? "none, it is quiet" : switches.joined(separator: ", ") + " switches on").",
            "Bluetooth: \(Bluetooth.isOn.map { $0 ? "on" : "off" } ?? "out of reach").",
        ].joined(separator: "\n")
    }
}
