import AppKit
import WindowsCore

/// What the module reads on this Mac, and proof that a window follows: `Forcequitter --check-windows`.
/// Says the apps and the places of their windows, never what the windows are called.
public enum WindowsCheck {
    /// - Parameter moves: Sends the window in front to the left half of its display and back
    ///   to where it was, to show that windows follow on this Mac.
    @MainActor public static func report(moves: Bool) -> String {
        let system = SystemWindows(), setup = system.setup()
        var lines = ["Allowed to move windows: \(system.isAllowed ? "yes" : "no")", "Desk: \(setup.title)"]
        for desk in setup.desks {
            lines.append("  \(desk.name)\(desk.isMain ? " (main)" : ""): \(text(desk.frame)), for windows \(text(desk.visible))")
        }
        // Behind the lock screen macOS shields every window, from this app like from any other.
        let isLocked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
        if isLocked { lines.append("The screen is locked: macOS hands out no window until it is unlocked.") }
        lines.append("What the apps answer:")
        lines += system.survey().map { "  " + $0 }
        let windows = system.windows()
        lines.append("Windows within reach: \(windows.count)")
        for window in windows {
            lines.append("  \(window.appName): \(text(window.frame))\(window.isMinimized ? ", minimized" : "") on \(setup.desk(for: window.frame)?.name ?? "no display")")
        }
        // What the window server lists beyond that: windows of the same apps that are on no
        // display right now, which is where other desktops show.
        let apps = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }.map(\.processIdentifier))
        let listed = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).filter { entry in
            guard entry[kCGWindowLayer as String] as? Int == 0, let pid = entry[kCGWindowOwnerPID as String] as? pid_t, apps.contains(pid),
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return frame.width >= 120 && frame.height >= 80
        }
        let shown = listed.count { $0[kCGWindowIsOnscreen as String] as? Bool == true }
        lines.append("The window server lists \(listed.count) windows of these apps, \(shown) of them on a display right now.")

        // A profile of this very moment has to lead every window back to the point it is at.
        let placements = Arranger.capture(windows, in: setup)
        let exact = zip(windows, placements).count { window, placement in Arranger.frame(for: placement, in: setup) == window.frame }
        lines.append("A profile taken now leads \(exact) of \(windows.count) windows back to the point.")

        guard moves else { return lines.joined(separator: "\n") }
        guard let window = windows.first(where: { !$0.isMinimized }), let desk = setup.desk(for: window.frame) else {
            return (lines + ["Nothing to move: no window within reach."]).joined(separator: "\n")
        }
        let target = Tile.leftHalf.frame(in: desk.visible, window: window.frame)
        let isMoved = system.move(window.ticket, to: target)
        let there = system.windows().first { $0.ticket == window.ticket }?.frame
        let isBack = system.move(window.ticket, to: window.frame)
        let back = system.windows().first { $0.ticket == window.ticket }?.frame
        lines.append("Sent the window of \(window.appName) to the left half \(text(target)): \(isMoved ? "taken" : "refused"), it came to rest at \(there.map(text) ?? "nowhere").")
        lines.append("Sent it back to \(text(window.frame)): \(isBack ? "taken" : "refused"), it is at \(back.map(text) ?? "nowhere")\(back == window.frame ? ", where it was" : "").")
        return lines.joined(separator: "\n")
    }

    private static func text(_ rect: CGRect) -> String {
        "\(Int(rect.width))x\(Int(rect.height)) at \(Int(rect.minX)),\(Int(rect.minY))"
    }
}
