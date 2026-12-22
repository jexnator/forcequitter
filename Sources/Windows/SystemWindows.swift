import AppKit
import ApplicationServices
import Hardware
import ModuleKit
import WindowsCore

/// The windows of this Mac, reached through the accessibility interface: the public way macOS
/// gives an app the user allowed to move the windows of other apps.
final class SystemWindows: WindowSystem, @unchecked Sendable {
    private let lock = NSLock()
    /// The windows handed out, by ticket.
    private var table: [Int: AXUIElement] = [:]
    /// The tickets of windows that were on a desktop not in front at the last look everywhere.
    private var elsewhere: Set<Int> = []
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

    var reachesEveryDesktop: Bool { DesktopWindows.isAvailable }

    func windows(everywhere: Bool) -> [OpenWindow] {
        let own = getpid(), order = Self.order(), listed = everywhere && reachesEveryDesktop ? Self.listed() : [:]
        // Which desktop a window is on is only asked for a profile, not at every look.
        let names = everywhere ? Self.names() : [:]
        var found: [(element: AXUIElement, app: NSRunningApplication, title: String, frame: CGRect, isMinimized: Bool, rank: Int, isAway: Bool)] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != own && app.bundleIdentifier != nil {
            let pid = app.processIdentifier, front: [AXUIElement] = Self.value(AXUIElementCreateApplication(pid), kAXWindowsAttribute) ?? []
            for window in front {
                guard let (title, frame, isMinimized) = Self.read(window) else { continue }
                let rank = isMinimized ? nil : order.firstIndex { $0.pid == pid && abs($0.frame.minX - frame.minX) < 2 && abs($0.frame.minY - frame.minY) < 2 }
                found.append((window, app, title, frame, isMinimized, rank ?? Int.max, false))
            }
            // What the window server lists for the app beyond what the app itself hands out is
            // on another desktop, or no window at all, which the search then does not find.
            guard let numbers = listed[pid] else { continue }
            let known = Set(front.compactMap(DesktopWindows.number(of:))), wanted = numbers.filter { !known.contains($0) }
            let elements = DesktopWindows.elements(of: pid, wanted: Set(wanted))
            for number in wanted {
                guard let window = elements[number], let (title, frame, isMinimized) = Self.read(window) else { continue }
                found.append((window, app, title, frame, isMinimized, Int.max, true))
            }
        }
        // A stable sort: windows the window server does not show keep the order their app gives
        // them, and what is on another desktop comes after everything that is in front.
        let sorted = found.enumerated().sorted { ($0.element.isAway ? 1 : 0, $0.element.rank, $0.offset) < ($1.element.isAway ? 1 : 0, $1.element.rank, $1.offset) }.map(\.element)
        return lock.withLock {
            let old = table
            table = [:]
            let windows = sorted.map { entry in
                let ticket = old.first { CFEqual($0.value, entry.element) }?.key ?? take()
                table[ticket] = entry.element
                var window = Self.window(ticket, entry.app, entry.title, entry.frame, entry.isMinimized, entry.isAway)
                window.desktop = Self.desktop(of: entry.element, among: names)
                return window
            }
            if everywhere {
                elsewhere = Set(windows.filter(\.isAway).map(\.ticket))
            } else {
                // A look at the desktop in front says nothing about the others: their windows keep their tickets.
                for ticket in elsewhere where table[ticket] == nil { table[ticket] = old[ticket] }
            }
            return windows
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
        return windows(everywhere: false).first { !$0.isMinimized }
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

    var bringsApps: Bool { reachesEveryDesktop && Desktops.isAvailable }

    func desktops() -> [Desktop] {
        bringsApps ? Desktops.all().map { Desktop(name: $0.name, display: $0.display, isInFront: $0.isInFront) } : []
    }

    func desktop(of ticket: Int) -> String? {
        lock.withLock { table[ticket] }.flatMap { Self.desktop(of: $0, among: Self.names()) }
    }

    @discardableResult func bring(appOf ticket: Int, to desktop: String) -> Bool {
        let all = Desktops.all()
        guard bringsApps, let program = program(of: ticket), let home = all.first(where: { $0.name == desktop }), Self.mayLeave(program, all) else { return false }
        return Desktops.bring(program, to: home)
    }

    /// Whether the app a window belongs to may be brought to another desktop at all.
    func mayLeave(appOf ticket: Int) -> Bool {
        program(of: ticket).map { Self.mayLeave($0, Desktops.all()) } ?? false
    }

    private func program(of ticket: Int) -> pid_t? {
        var program: pid_t = 0
        guard let window = lock.withLock({ table[ticket] }), AXUIElementGetPid(window, &program) == .success else { return nil }
        return program
    }

    private static func mayLeave(_ program: pid_t, _ desktops: [Desktops.Desktop]) -> Bool {
        !isTied(program) && !fillsADesktop(program, besides: desktops)
    }

    /// Whether the user tied an app to a desktop, or to all of them, under Options in the Dock.
    /// That choice stands above a profile, and bringing the app elsewhere would undo it.
    private static func isTied(_ program: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: program)?.bundleIdentifier,
              let ties = CFPreferencesCopyAppValue("app-bindings" as CFString, "com.apple.spaces" as CFString) as? [String: Any] else { return false }
        return ties.contains { $0.key.caseInsensitiveCompare(app) == .orderedSame && ($0.value as? String)?.isEmpty == false }
    }

    /// Whether a window of an app is on a desktop that is not one of the ordinary ones: it is
    /// full screen, and would be torn out of there.
    private static func fillsADesktop(_ program: pid_t, besides ordinary: [Desktops.Desktop]) -> Bool {
        let numbers = Set(ordinary.map(\.number))
        return listed()[program]?.contains { !numbers.isSuperset(of: Desktops.numbers(of: $0)) } ?? false
    }

    /// The names of the desktops by the numbers the window server uses.
    private static func names() -> [UInt64: String] {
        Dictionary(Desktops.all().map { ($0.number, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// Nil for a window that is on none of the desktops, or on several at once.
    private static func desktop(of window: AXUIElement, among names: [UInt64: String]) -> String? {
        guard !names.isEmpty, let number = DesktopWindows.number(of: window) else { return nil }
        let places = Desktops.numbers(of: number)
        return places.count == 1 ? names[places[0]] : nil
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

    func path(of app: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app)?.path
    }

    var isAttended: Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) == 0 && (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true
    }

    func watch(_ what: Attention, _ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        final class Tokens: @unchecked Sendable {
            var all: [(NotificationCenter, NSObjectProtocol)] = []
        }
        let tokens = Tokens(), workspace = NSWorkspace.shared.notificationCenter
        let names: [(NotificationCenter, Notification.Name)] = switch what {
        case .reach:
            [(workspace, NSWorkspace.activeSpaceDidChangeNotification), (workspace, NSWorkspace.didLaunchApplicationNotification),
             (workspace, NSWorkspace.didTerminateApplicationNotification), (.default, NSApplication.didChangeScreenParametersNotification)]
        case .displays:
            [(.default, NSApplication.didChangeScreenParametersNotification)]
        case .arrival:
            // No document names a word for the unlocked screen. Without it the app that comes to
            // the front after the lock screen says as much.
            [(workspace, NSWorkspace.screensDidWakeNotification), (workspace, NSWorkspace.didActivateApplicationNotification),
             (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked"))]
        }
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

    private static func window(_ ticket: Int, _ app: NSRunningApplication, _ title: String, _ frame: CGRect, _ isMinimized: Bool, _ isAway: Bool = false) -> OpenWindow {
        OpenWindow(ticket: ticket, app: app.bundleIdentifier ?? "", appName: app.localizedName ?? app.bundleIdentifier ?? "", appPath: app.bundleURL?.path ?? "",
                   title: title, frame: frame, isMinimized: isMinimized, isAway: isAway)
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

    /// The numbers of everything the window server lists as a window of an app, on whatever
    /// desktop, from the front to the back. Not all of it is a window a user would call one.
    private static func listed() -> [pid_t: [CGWindowID]] {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var numbers: [pid_t: [CGWindowID]] = [:]
        for entry in list {
            guard entry[kCGWindowLayer as String] as? Int == 0, let pid = entry[kCGWindowOwnerPID as String] as? pid_t, let number = entry[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds), frame.width >= 100, frame.height >= 60 else { continue }
            numbers[pid, default: []].append(number)
        }
        return numbers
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
