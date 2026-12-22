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
        if system.bringsApps {
            // What a profile could do with the desktops of this moment, read and not tried.
            let apps = Dictionary(grouping: windows, by: \.app).values, whole = apps.filter { Set($0.compactMap(\.desktop)).count == 1 }
            let bound = apps.filter { !system.mayLeave(appOf: $0[0].ticket) }.map { $0[0].appName }.sorted()
            lines.append("Of \(windows.count { $0.desktop != nil }) of them the desktop is known. \(whole.count) of \(apps.count) apps have theirs on one desktop and follow a profile there.")
            lines.append("Apps that stay whatever a profile says, tied in the Dock or full screen: \(bound.isEmpty ? "none" : bound.joined(separator: ", "))")
        } else {
            lines.append("macOS has no way here to bring an app to another desktop: windows stay on the one they are on.")
        }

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

    // MARK: Desktops

    /// The word that makes this program open the window the check below moves about.
    public static let holding = "--hold-window"

    /// Proof that an app follows to another desktop on this macOS: `Forcequitter --check-windows-desktops`.
    /// A second process of this app opens a small window for it, so that no window of the user is touched.
    @MainActor public static func desktops() -> String {
        let system = SystemWindows(), before = system.desktops()
        var lines = ["Allowed to move windows: \(system.isAllowed ? "yes" : "no")", "Way to bring an app to another desktop: \(system.bringsApps ? "there" : "gone, windows stay on the desktop they are on")"]
        guard system.isAllowed, system.bringsApps, let program = Bundle.main.executableURL, let app = Bundle.main.bundleIdentifier else { return lines.joined(separator: "\n") }
        let displays = before.reduce(into: [String]()) { if !$0.contains($1.display) { $0.append($1.display) } }
        lines.append("Desktops: " + displays.map { display in "\(before.count { $0.display == display })" }.joined(separator: " and ") + " on \(displays.count == 1 ? "one display" : "\(displays.count) displays")")
        let holder = Process(), leash = Pipe()
        holder.executableURL = program
        holder.arguments = [holding]
        holder.standardInput = leash
        guard (try? holder.run()) != nil else { return (lines + ["The window for the check did not open."]).joined(separator: "\n") }
        // The window goes when its process loses hold of this one, however the check ends.
        defer { try? leash.fileHandleForWriting.close() }
        func look() -> OpenWindow? { system.windows(everywhere: true).first { $0.app == app } }
        func wait(_ seconds: TimeInterval, until isDone: () -> Bool) -> Int? {
            let start = Date()
            while Date().timeIntervalSince(start) < seconds {
                if isDone() { return Int(Date().timeIntervalSince(start) * 1000) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            return nil
        }
        guard wait(8, until: { look()?.desktop != nil }) != nil, let window = look(), let home = window.desktop, let display = before.first(where: { $0.name == home })?.display,
              let other = before.first(where: { $0.display == display && $0.name != home })?.name else {
            return (lines + ["Nothing to show: no window came up, or its display has a single desktop."]).joined(separator: "\n")
        }
        func bring(_ what: String, to desktop: String) {
            let isTaken = system.bring(appOf: window.ticket, to: desktop)
            let time = wait(1) { system.desktop(of: window.ticket) == desktop }
            lines.append("\(what): \(isTaken ? "taken" : "refused"), \(time.map { "there after \($0) ms" } ?? "it did not arrive")")
        }
        bring("A window brought to another desktop", to: other)
        let isListed = look().map { $0.ticket == window.ticket && $0.isAway && $0.frame == window.frame } ?? false
        lines.append("It is found there as the same window, at its place: \(isListed ? "yes" : "no")")
        bring("Brought back", to: home)
        // The way of a minimized window: up where it is in sight, and over from there.
        system.setMinimized(true, window.ticket)
        _ = wait(1.2) { false }
        system.setMinimized(false, window.ticket)
        bring("Brought over right after it was minimized and came up again", to: other)
        _ = wait(1) { false }
        lines.append("It stays there, and is up: \(system.desktop(of: window.ticket) == other && look()?.isMinimized == false ? "yes" : "no")")
        lines.append("The desktops in front never changed: \(system.desktops() == before ? "yes" : "no")")
        return lines.joined(separator: "\n")
    }

    /// The window for the check, open for as long as the process that asked for it holds on.
    @MainActor public static func holdWindow() -> Never {
        NSApplication.shared.setActivationPolicy(.regular)
        let area = NSScreen.screens.first?.visibleFrame ?? .zero
        let window = NSWindow(contentRect: NSRect(x: area.maxX - 340, y: area.minY + 40, width: 300, height: 120), styleMask: [.titled, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Forcequitter check"
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        Thread.detachNewThread {
            // Nothing is ever written: this returns when the other end is gone.
            _ = FileHandle.standardInput.readDataToEndOfFile()
            exit(EXIT_SUCCESS)
        }
        let end = Date().addingTimeInterval(30)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(1)) }
        exit(EXIT_SUCCESS)
    }

    private static func text(_ rect: CGRect) -> String {
        "\(Int(rect.width))x\(Int(rect.height)) at \(Int(rect.minX)),\(Int(rect.minY))"
    }
}
