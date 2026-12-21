import AppKit
import ApplicationServices
import ModuleKit
import WindowsCore

/// The windows of this Mac, reached through the accessibility interface: the public way macOS
/// gives an app the user allowed to move the windows of other apps.
final class SystemWindows: WindowSystem, @unchecked Sendable {
    private let lock = NSLock()
    /// The windows handed out, by ticket.
    private var table: [Int: AXUIElement] = [:]
    private var next = 1

    init() {
        // For everything this process asks over the interface, windows included: an app that
        // hangs must not hold up the look at all the others, or a key press, for the six
        // seconds that are the default. A second is room enough for an app that builds its
        // answer only when first asked.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
    }

    var isAllowed: Bool { Permission.accessibility.isGranted }

    func askForAccess() {
        Permission.accessibility.request()
    }

    @MainActor func setup() -> Setup {
        let screens = NSScreen.screens
        // AppKit counts from the bottom left of the display with the menu bar, windows from its top left.
        let height = screens.first?.frame.height ?? 0
        func flip(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
        }
        return Setup(screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = CGDirectDisplayID(number.uint32Value)
            return Desk(identity: DeskIdentity(vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id)),
                        name: screen.localizedName, frame: flip(screen.frame), visible: flip(screen.visibleFrame), isMain: CGDisplayIsMain(id) != 0)
        })
    }

    func windows() -> [OpenWindow] {
        let own = getpid(), order = Self.order()
        var found: [(element: AXUIElement, app: NSRunningApplication, title: String, frame: CGRect, isMinimized: Bool, rank: Int)] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != own && app.bundleIdentifier != nil {
            for (window, title, frame, isMinimized) in Self.elements(of: app.processIdentifier) {
                let rank = isMinimized ? nil : order.firstIndex { $0.pid == app.processIdentifier && abs($0.frame.minX - frame.minX) < 2 && abs($0.frame.minY - frame.minY) < 2 }
                found.append((window, app, title, frame, isMinimized, rank ?? Int.max))
            }
        }
        // A stable sort: windows the window server does not show keep the order their app gives them.
        let sorted = found.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
        return lock.withLock {
            let old = table
            table = [:]
            return sorted.map { entry in
                let ticket = old.first { CFEqual($0.value, entry.element) }?.key ?? take()
                table[ticket] = entry.element
                return Self.window(ticket, entry.app, entry.title, entry.frame, entry.isMinimized)
            }
        }
    }

    func front() -> OpenWindow? {
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(), app.bundleIdentifier != nil {
            let element = Self.element(of: app)
            for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
                guard let window = Self.element(element, attribute), let (title, frame, isMinimized) = Self.read(window) else { continue }
                return Self.window(ticket(for: window), app, title, frame, isMinimized)
            }
        }
        // Forcequitter itself is in front, with its panel open: the window right behind it.
        return windows().first { !$0.isMinimized }
    }

    @discardableResult func move(_ ticket: Int, to frame: CGRect) -> Bool {
        guard let window = lock.withLock({ table[ticket] }) else { return false }
        var origin = frame.origin, size = frame.size, pid: pid_t = 0
        guard let place = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else { return false }
        // An app that animates its windows for assistive tools moves them late and short of
        // where they were sent: that is put to rest for the moment of the move.
        let app = AXUIElementGetPid(window, &pid) == .success ? AXUIElementCreateApplication(pid) : nil
        let animates = app.flatMap { Self.value($0, "AXEnhancedUserInterface") as Bool? } == true
        if animates, let app { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        defer { if animates, let app { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) } }
        // The size first, so that it fits where it goes, then the place, then the size again:
        // the display it left may have held it smaller. A window of a fixed size still moves.
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
        let isMoved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, place) == .success
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
        return isMoved
    }

    @discardableResult func setMinimized(_ isMinimized: Bool, _ ticket: Int) -> Bool {
        guard let window = lock.withLock({ table[ticket] }) else { return false }
        return AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, isMinimized ? kCFBooleanTrue : kCFBooleanFalse) == .success
    }

    func raise(_ ticket: Int) {
        guard let window = lock.withLock({ table[ticket] }) else { return }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    func isRunning(_ app: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: app).isEmpty
    }

    func open(_ app: String) async -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        // Arranging windows is no reason to take the keyboard away from what the user is in.
        configuration.activates = false
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { running, _ in continuation.resume(returning: running != nil) }
        }
    }

    func watch(_ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        final class Tokens: @unchecked Sendable {
            var all: [(NotificationCenter, NSObjectProtocol)] = []
        }
        let tokens = Tokens(), workspace = NSWorkspace.shared.notificationCenter
        let names: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.activeSpaceDidChangeNotification), (workspace, NSWorkspace.didLaunchApplicationNotification),
            (workspace, NSWorkspace.didTerminateApplicationNotification), (.default, NSApplication.didChangeScreenParametersNotification),
        ]
        tokens.all = names.map { center, name in (center, center.addObserver(forName: name, object: nil, queue: .main) { _ in onChange() }) }
        return {
            for (center, token) in tokens.all { center.removeObserver(token) }
            tokens.all = []
        }
    }

    /// What every app answers when asked for its windows, and why one of them is left out: for
    /// the check, where "no windows" has to say why.
    func survey() -> [String] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != getpid() }.map { app in
            var value: CFTypeRef?
            let answer = AXUIElementCopyAttributeValue(Self.element(of: app), kAXWindowsAttribute as CFString, &value)
            guard answer == .success, let windows = value as? [AXUIElement] else { return "\(app.localizedName ?? "?"): no answer (\(answer.rawValue))" }
            let kinds = windows.map { window in
                [Self.value(window, kAXSubroleAttribute) as String? ?? "of no kind", Self.value(window, "AXFullScreen") as Bool? == true ? "fills a desktop of its own" : nil,
                 Self.value(window, kAXMinimizedAttribute) as Bool? == true ? "minimized" : nil].compactMap { $0 }.joined(separator: ", ")
            }
            return "\(app.localizedName ?? "?"): \(windows.count == 1 ? "1 window" : "\(windows.count) windows")\(kinds.isEmpty ? "" : " (\(kinds.joined(separator: "; ")))")"
        }
    }

    // MARK: The accessibility interface

    /// Call with the lock held.
    private func take() -> Int {
        defer { next += 1 }
        return next
    }

    /// The ticket of a window: the one it has, or a new one. A window keeps its ticket for as
    /// long as it lives.
    func ticket(for window: AXUIElement) -> Int {
        lock.withLock {
            let ticket = table.first { CFEqual($0.value, window) }?.key ?? take()
            table[ticket] = window
            return ticket
        }
    }

    /// The ordinary windows of one program, as the interface hands them out, front to back.
    static func elements(of pid: pid_t) -> [(element: AXUIElement, title: String, frame: CGRect, isMinimized: Bool)] {
        (value(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as [AXUIElement]? ?? []).compactMap { window in
            read(window).map { (window, $0.title, $0.frame, $0.isMinimized) }
        }
    }

    private static func window(_ ticket: Int, _ app: NSRunningApplication, _ title: String, _ frame: CGRect, _ isMinimized: Bool) -> OpenWindow {
        OpenWindow(ticket: ticket, app: app.bundleIdentifier ?? "", appName: app.localizedName ?? app.bundleIdentifier ?? "", appPath: app.bundleURL?.path ?? "",
                   title: title, frame: frame, isMinimized: isMinimized)
    }

    private static func element(of app: NSRunningApplication) -> AXUIElement {
        AXUIElementCreateApplication(app.processIdentifier)
    }

    /// What a window says about itself. Nil for what is not an ordinary window (a sheet, a
    /// palette) and for one that fills a desktop of its own, which cannot be placed.
    private static func read(_ window: AXUIElement) -> (title: String, frame: CGRect, isMinimized: Bool)? {
        guard value(window, kAXSubroleAttribute) as String? == kAXStandardWindowSubrole, value(window, "AXFullScreen") as Bool? != true,
              let frame = frame(of: window) else { return nil }
        return (value(window, kAXTitleAttribute) ?? "", frame, value(window, kAXMinimizedAttribute) ?? false)
    }

    private static func raw(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func value<Value>(_ element: AXUIElement, _ attribute: String) -> Value? {
        raw(element, attribute) as? Value
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = raw(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        // Checked one line up; Core Foundation types have no conditional cast.
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    /// Where a window is and how large, which the interface hands over packed.
    private static func frame(of window: AXUIElement) -> CGRect? {
        guard let place = raw(window, kAXPositionAttribute), let extent = raw(window, kAXSizeAttribute),
              CFGetTypeID(place) == AXValueGetTypeID(), CFGetTypeID(extent) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(place, to: AXValue.self), .cgPoint, &origin), AXValueGetValue(unsafeDowncast(extent, to: AXValue.self), .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// The windows on screen from the front to the back, as the window server has them.
    private static func order() -> [(pid: pid_t, frame: CGRect)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { entry in
            guard entry[kCGWindowLayer as String] as? Int == 0, let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return (pid, frame)
        }
    }
}
