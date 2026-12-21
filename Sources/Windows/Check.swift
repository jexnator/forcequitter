import AppKit
import WindowsCore

/// What the module reads on this Mac, and proof that a window follows: `Forcequitter --check-windows`.
/// Says the apps and the places of their windows, never what the windows are called.
public enum WindowsCheck {
    /// - Parameter moves: Sends the window in front to the left half of its display and back
    ///   to where it was, and one on another desktop a few points aside and back, to show that
    ///   windows follow on this Mac.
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
        let start = Date(), windows = system.windows(everywhere: true), took = Int(Date().timeIntervalSince(start) * 1000)
        let front = windows.filter { !$0.isAway }, away = windows.filter(\.isAway)
        func line(_ window: OpenWindow) -> String {
            "  \(window.appName): \(text(window.frame))\(window.isMinimized ? ", minimized" : "") on \(setup.desk(for: window.frame)?.name ?? "no display")"
        }
        lines.append("Windows within reach on the desktops in front: \(front.count)")
        lines += front.map(line)
        lines.append(system.reachesEveryDesktop ? "Windows within reach on other desktops: \(away.count)" : "Other desktops are out of reach on this macOS: a profile holds one desktop at a time.")
        lines += away.map(line)
        lines.append("All of them read in \(took) ms.")
        // What the window server lists beyond that is more than windows, which is why it only counts.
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
        if let window = front.first(where: { !$0.isMinimized }), let desk = setup.desk(for: window.frame) {
            let target = Tile.leftHalf.frame(in: desk.visible, window: window.frame)
            let isMoved = system.move(window.ticket, to: target)
            let there = system.windows(everywhere: false).first { $0.ticket == window.ticket }?.frame
            let isBack = system.move(window.ticket, to: window.frame)
            let back = system.windows(everywhere: false).first { $0.ticket == window.ticket }?.frame
            lines.append("Sent the window of \(window.appName) to the left half \(text(target)): \(isMoved ? "taken" : "refused"), it came to rest at \(there.map(text) ?? "nowhere").")
            lines.append("Sent it back to \(text(window.frame)): \(isBack ? "taken" : "refused"), it is at \(back.map(text) ?? "nowhere")\(back == window.frame ? ", where it was" : "").")
        } else {
            lines.append("Nothing to move in front: no window within reach.")
        }
        // The same on a desktop that is not in front, by a few points only: nobody looks at it.
        if let window = away.first(where: { !$0.isMinimized }) {
            let target = window.frame.offsetBy(dx: 40, dy: 30)
            let isMoved = system.move(window.ticket, to: target)
            let there = system.windows(everywhere: true).first { $0.ticket == window.ticket }
            let isBack = system.move(window.ticket, to: window.frame)
            let back = system.windows(everywhere: true).first { $0.ticket == window.ticket }
            lines.append("Sent a window of \(window.appName) on another desktop to \(text(target)): \(isMoved ? "taken" : "refused"), it came to rest at \(there.map { text($0.frame) } ?? "nowhere").")
            lines.append("Sent it back: \(isBack ? "taken" : "refused"), it is at \(back.map { text($0.frame) } ?? "nowhere")\(back?.frame == window.frame ? ", where it was" : "")"
                + (back?.isAway == true ? ", and still on its desktop." : "."))
        }
        return lines.joined(separator: "\n")
    }

    private static func text(_ rect: CGRect) -> String {
        "\(Int(rect.width))x\(Int(rect.height)) at \(Int(rect.minX)),\(Int(rect.minY))"
    }
}
