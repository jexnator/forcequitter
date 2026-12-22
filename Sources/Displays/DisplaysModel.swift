import AppKit
import DisplaysCore
import ForcequitterKit
import Hardware
import ModuleKit
import Observation

/// State and behaviour behind the display controls. Lives on the main actor; talking to a display
/// happens on the queue of `Monitors`.
@MainActor
@Observable
public final class DisplaysModel {
    /// Fixed content for previews and tests.
    struct Fixture: Sendable {
        var monitors: [Monitor] = []
        var names: [CGDirectDisplayID: String] = [:]
        var shades: [CGDirectDisplayID: Double] = [:]
        var usesKeys = false
        var movesTogether = false
        var followsBacklight = false
        var keysAllowed = true
        var userName = "jexnator"
        /// Stands in for the backlight of the Mac's own panel. Without one, nothing is touched.
        var backlight = Backlight.none
    }

    private(set) var monitors: [Monitor] = []
    /// How much of its light the shade takes from a display. No entry means no shade.
    private(set) var shades: [CGDirectDisplayID: Double] = [:]
    private(set) var usesKeys = false
    /// Whatever moves one display moves them all: a slider, a key.
    private(set) var movesTogether = false
    /// The other displays go along when macOS moves the backlight of the built-in one.
    private(set) var followsBacklight = false
    /// False once macOS has refused to let the keys be taken over.
    private(set) var keysAllowed = true
    /// True until the displays have been asked for the first time.
    private(set) var isLooking = false

    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let engine: Monitors
    @ObservationIgnored private let backlight: Backlight
    @ObservationIgnored private let fixture: Fixture?
    @ObservationIgnored private let store: Store<DisplaySettings>
    @ObservationIgnored private var settings = DisplaySettings()
    @ObservationIgnored let greeting: String
    @ObservationIgnored private let curtain = Shades()
    @ObservationIgnored private let hud = HUD()
    @ObservationIgnored private var keyTap: Hold?
    @ObservationIgnored private var hudExpiry: Hold?
    @ObservationIgnored private var pendingLook: Hold?
    /// The volume a display had before it was muted, to come back to.
    @ObservationIgnored private var muted: [CGDirectDisplayID: Int] = [:]
    @ObservationIgnored private var convoy = Convoy()
    @ObservationIgnored private var isOnScreen = false
    /// The displays whose backlight is being followed, and the way to stop.
    @ObservationIgnored private var followed: (displays: [CGDirectDisplayID], hold: Hold?) = ([], nil)
    /// When a value was last changed here, and when a backlight macOS looks after was, in seconds
    /// since the Mac started.
    @ObservationIgnored private var changedAt = 0.0
    @ObservationIgnored private var litAt = 0.0
    @ObservationIgnored private var glance: Hold?

    public convenience init(context: ModuleContext) {
        self.init(context: context, fixture: nil)
    }

    init(context: ModuleContext, fixture: Fixture?, engine: Monitors = Monitors()) {
        self.context = context
        self.fixture = fixture
        self.engine = engine
        // A fixture never reaches the real panel of the Mac it is shown or tested on.
        backlight = fixture?.backlight ?? .system
        store = Store(file: context.directory.appending(path: "displays.json"))
        let name = fixture?.userName ?? NSFullUserName().split(separator: " ").first.map(String.init)
        greeting = name.map { "How bright, \($0)?" } ?? "How bright?"
        if let fixture {
            monitors = fixture.monitors
            shades = fixture.shades
            usesKeys = fixture.usesKeys
            movesTogether = fixture.movesTogether
            followsBacklight = fixture.followsBacklight
            keysAllowed = fixture.keysAllowed
        } else {
            settings = store.load() ?? DisplaySettings()
            usesKeys = settings.usesKeys
            movesTogether = settings.movesTogether ?? false
            followsBacklight = settings.followsBacklight ?? false
            isLooking = true
        }
    }

    private var isLive: Bool { fixture == nil }

    // MARK: Lifecycle

    public func start() {
        guard isLive else { return }
        // Plugged in, unplugged, rearranged, back from sleep: each of these changes what can be
        // reached and how. macOS says so; nothing has to be polled.
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        let changed = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaysChanged() }
        }
        let woke = workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaysChanged() }
        }
        context.hold("Follows display changes") {
            center.removeObserver(changed)
            workspace.removeObserver(woke)
        }
        look()
    }

    public func attention(_ isOnScreen: Bool) {
        self.isOnScreen = isOnScreen
        // A value may have been changed on the display itself. Ask again before showing numbers.
        if isOnScreen, isLive { look() }
        followBacklight()
    }

    public func stop() {
        curtain.show([:])
        hud.hide()
    }

    private func displaysChanged() {
        // What was listened to may be another panel now, or the same one after a night's sleep.
        followed.hold?.release()
        followed = ([], nil)
        // A change comes as a burst of notices, and a display needs a moment before it answers.
        pendingLook?.release()
        pendingLook = context.after(0.8) { [weak self] in self?.look() }
    }

    private func look() {
        let start = Self.now
        // The module may be switched off while the displays are still answering.
        Task { [weak self, engine] in
            let found = await engine.survey()
            self?.apply(found, askedAt: start)
        }
    }

    private func apply(_ found: [Monitor], askedAt start: Double) {
        isLooking = false
        var found = found
        for index in found.indices {
            guard let known = monitors.first(where: { $0.id == found[index].id && $0.reach == found[index].reach }), !known.readings.isEmpty else { continue }
            // A slider was moved while the displays were still answering: what it says is newer.
            // And a backlight macOS has moved since is caught up with below, so that the others
            // can go along.
            if changedAt > start || known.reach == .native { found[index].readings = known.readings }
        }
        if found != monitors { monitors = found }
        // A display brings its shade back with it; one that is gone takes it along.
        let remembered = found.reduce(into: [CGDirectDisplayID: Double]()) { result, monitor in
            let amount = settings.shade(for: monitor.screen.identity)
            if amount > 0 { result[monitor.id] = amount }
        }
        if remembered != shades, changedAt <= start { shades = remembered }
        curtain.show(shades)
        armKeys()
        followBacklight()
        catchUp()
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: What the views read

    func name(of monitor: Monitor) -> String {
        if let name = fixture?.names[monitor.id] { return name }
        return NSScreen.screens.first { $0.displayID == monitor.id }?.localizedName ?? monitor.name
            ?? (monitor.screen.isBuiltin ? "Built-in display" : "Display")
    }

    /// Where a display stands, its own light and the shade over it.
    func level(of monitor: Monitor) -> Level {
        Level(brightness: monitors.first { $0.id == monitor.id }?.readings[.brightness], shade: shade(of: monitor))
    }

    /// Where a setting stands between 0 and 1.
    func fraction(_ control: Control, of monitor: Monitor) -> Double {
        monitors.first { $0.id == monitor.id }?.readings[control]?.fraction ?? 0
    }

    func shade(of monitor: Monitor) -> Double {
        shades[monitor.id] ?? 0
    }

    /// The displays macOS does not look after.
    var externals: [Monitor] { monitors.filter { $0.reach != .native } }

    /// The keys are switched on, and macOS has not let Forcequitter have them.
    var keysNeedPermission: Bool { usesKeys && !keysAllowed }

    /// There is a display whose light macOS sets, others that could go along, and macOS tells.
    var canFollowBacklight: Bool {
        backlight.tells && !externals.isEmpty && monitors.contains { $0.reach == .native && $0.readings[.brightness] != nil }
    }

    // MARK: Changes

    /// The displays that take the same way when this one is moved: all of them if they move
    /// together, and those that follow the built-in display if it is that one.
    private func company(of monitor: Monitor) -> [Monitor] {
        if movesTogether { return monitors.filter { $0.id != monitor.id } }
        return followsBacklight && monitor.reach == .native ? externals : []
    }

    /// A slider is at another place between 0 and 1.
    func move(_ monitor: Monitor, to position: Double) {
        let before = level(of: monitor), after = before.moved(to: position), others = company(of: monitor)
        put(after, on: monitor, isFinal: false)
        convoy.forget(monitor.id)
        shift(others, by: after.light - before.light)
        // Below its own zero the shade takes over, for every display that is down to zero as well.
        guard after.brightness != nil, after.shade != before.shade else { return }
        for other in others {
            let level = level(of: other)
            if level.brightness?.current == 0 { put(Level(brightness: level.brightness, shade: after.shade), on: other, isFinal: false) }
        }
    }

    /// A slider was let go.
    func commit() {
        convoy.settle()
        if isLive { save() }
    }

    /// One step of a single display, with everything that goes along.
    func nudge(_ monitor: Monitor, up: Bool) {
        step([monitor] + company(of: monitor), up: up)
    }

    /// One press of a brightness key on one display, or on several that move together.
    func step(_ displays: [Monitor], up: Bool, fine: Bool = false) {
        catchUp()
        let isDark = displays.allSatisfy { level(of: $0).light == 0 }
        for display in displays {
            let level = level(of: display)
            // The shade comes last on the way down, once every display is at its end, and goes
            // first on the way up. In between they keep their distance.
            let isShading = level.brightness != nil && (up ? level.shade > 0 : isDark)
            if displays.count == 1 || isShading {
                put(level.stepped(up: up, fine: fine), on: display)
                if displays.count == 1 { convoy.forget(display.id) }
            } else {
                put(convoy.move(display.id, from: level, by: Level.stride(up: up, fine: fine)), on: display)
            }
            sign(display)
        }
        convoy.settle()
    }

    /// Sets the light of some displays to the same share of what each can do, and lifts their shade.
    func set(_ displays: [Monitor], to light: Double) {
        catchUp()
        let lead = displays.first { $0.reach == .native }, before = lead.map { level(of: $0).light }
        for display in displays {
            put(Level(brightness: level(of: display).brightness).lit(light), on: display)
            convoy.forget(display.id)
        }
        guard followsBacklight, let lead, let before else { return }
        shift(externals.filter { external in !displays.contains { $0.id == external.id } }, by: level(of: lead).light - before)
        convoy.settle()
    }

    func set(_ control: Control, of monitor: Monitor, to fraction: Double) {
        guard let reading = monitors.first(where: { $0.id == monitor.id })?.readings[control] else { return }
        send(control, reading.at(fraction), to: monitor)
    }

    /// - Parameter isFinal: False while a slider is still being dragged, so that one drag is one write to disk.
    func setShade(_ amount: Double, of monitor: Monitor, isFinal: Bool = true) {
        let amount = min(max(amount, 0), Level.deepest)
        shades[monitor.id] = amount > 0.0005 ? amount : nil
        changedAt = Self.now
        guard isLive else { return }
        curtain.show(shades)
        settings.setShade(amount, for: monitor.screen.identity)
        if isFinal { save() }
    }

    func stopDimming() {
        for monitor in monitors where shades[monitor.id] != nil { setShade(0, of: monitor) }
    }

    func toggleKeys() {
        usesKeys.toggle()
        settings.usesKeys = usesKeys
        guard isLive else { return }
        save()
        if usesKeys, !Permission.accessibility.isGranted { Permission.accessibility.request() }
        armKeys()
    }

    func toggleTogether() {
        movesTogether.toggle()
        convoy = Convoy()
        settings.movesTogether = movesTogether
        if isLive { save() }
    }

    func toggleFollowing() {
        followsBacklight.toggle()
        settings.followsBacklight = followsBacklight
        followBacklight()
        if isLive { save() }
    }

    /// Takes a display to a level: its own part goes to the display, the rest is the shade's.
    private func put(_ level: Level, on monitor: Monitor, isFinal: Bool = true) {
        if let brightness = level.brightness { send(.brightness, brightness, to: monitor) }
        if level.shade != shade(of: monitor) { setShade(level.shade, of: monitor, isFinal: isFinal) }
    }

    private func shift(_ displays: [Monitor], by way: Double) {
        guard way != 0 else { return }
        for display in displays { put(convoy.move(display.id, from: level(of: display), by: way), on: display, isFinal: false) }
    }

    /// Changes a setting. Shown at once; the display follows as fast as it can.
    private func send(_ control: Control, _ reading: Reading, to monitor: Monitor) {
        guard let index = monitors.firstIndex(where: { $0.id == monitor.id }), let known = monitors[index].readings[control], known != reading else { return }
        if monitors[index].reach == .native {
            // Nothing is shown that macOS did not take.
            guard backlight.set(monitor.id, reading.fraction) else { return }
            litAt = Self.now
        } else if isLive {
            engine.set(control, of: monitor.id, to: reading.current)
        }
        monitors[index].readings[control] = reading
        changedAt = Self.now
    }

    // MARK: The backlight macOS looks after

    /// Listens to the backlight while its slider can be seen, and beyond that only if the other
    /// displays are to go along.
    private func followBacklight() {
        let wanted = isOnScreen || followsBacklight ? monitors.filter { $0.reach == .native && $0.readings[.brightness] != nil }.map(\.id) : []
        guard wanted != followed.displays else { return }
        followed.hold?.release()
        let ends = wanted.compactMap { id in
            backlight.watch(id) { [weak self] _ in Task { @MainActor in self?.backlightMoved() } }
        }
        followed = (wanted, ends.isEmpty ? nil : context.hold("Follows the backlight macOS sets") { ends.forEach { $0() } })
    }

    /// macOS says that a backlight has moved. It is read a moment later, in one go with whatever
    /// comes right behind: macOS dims in many small steps, and a display is not to be sent them all.
    private func backlightMoved() {
        guard glance == nil else { return }
        // A change made here comes back as well, and must not pull a slider back that is long
        // further on. Things have to be calm for that.
        glance = context.after(max(0.1, litAt + 0.5 - Self.now)) { [weak self] in
            guard let self else { return }
            glance = nil
            if Self.now < litAt + 0.5 { backlightMoved() } else { catchUp() }
        }
    }

    /// Takes over where the backlights stand, and lets the others go along if they are to.
    private func catchUp() {
        for index in monitors.indices where monitors[index].reach == .native {
            guard let before = monitors[index].readings[.brightness], let level = backlight.level(monitors[index].id) else { continue }
            let after = before.at(level)
            guard after != before else { continue }
            monitors[index].readings[.brightness] = after
            if followsBacklight { shift(externals, by: after.fraction - before.fraction) }
        }
    }

    // MARK: Keys

    /// One press of a brightness key, as the tap sees it.
    /// - Returns: Whether the key was dealt with here for good and must not travel on.
    func brightnessKey(up: Bool, fine: Bool = false, pointer: CGDirectDisplayID?, isPress: Bool = true) -> Bool {
        guard let route = KeyRouting.brightness(under: pointer, in: monitors, together: movesTogether) else { return false }
        if isPress { step(route.targets, up: up, fine: fine) }
        return !route.passesOn
    }

    /// One press of a volume key or of mute, as the tap sees it.
    /// - Parameters:
    ///   - output: Name of the device the sound goes to, if that is a display whose volume macOS cannot set.
    ///   - isMuted: Whether macOS has the sound muted right now, before it sees this key; nil if it cannot tell.
    /// - Returns: Whether the key was dealt with here for good and must not travel on.
    func volumeKey(_ key: MediaKey, fine: Bool = false, output: String?, isMuted: Bool? = nil, isPress: Bool = true) -> Bool {
        guard let route = KeyRouting.volume(for: output, in: monitors, together: movesTogether) else { return false }
        guard isPress else { return !route.passesOn }
        for monitor in route.targets {
            guard let reading = monitors.first(where: { $0.id == monitor.id })?.readings[.volume] else { continue }
            var next = reading.stepped(up: key == .volumeUp, fine: fine)
            if key == .mute {
                // Displays have no mute that can be relied on. Zero and back does the same everywhere.
                // Where macOS takes the key as well, the display follows what macOS is about to do,
                // so that the two never end up one silent and one loud.
                let silences = route.passesOn ? !(isMuted ?? (reading.current == 0)) : reading.current > 0
                if silences {
                    if reading.current > 0 { muted[monitor.id] = reading.current }
                    next = reading.at(0)
                } else {
                    let before = reading.current > 0 ? reading.current : muted[monitor.id] ?? reading.maximum / 4
                    next = Reading(current: before, maximum: reading.maximum)
                    muted[monitor.id] = nil
                }
            }
            send(.volume, next, to: monitor)
            sign(next.current == 0 ? "speaker.slash" : "speaker.wave.2", next.fraction, on: monitor)
        }
        return !route.passesOn
    }

    /// Listens for the keys only while they are wanted and there is a display they could act on.
    private func armKeys() {
        guard isLive else { return }
        guard usesKeys, !externals.isEmpty else {
            keyTap?.release()
            keyTap = nil
            keysAllowed = !usesKeys || Permission.accessibility.isGranted
            return
        }
        if keyTap == nil {
            // Media keys travel as "system defined" events, kind 14, and nothing else is looked at.
            keyTap = context.tap(CGEventMask(1) << 14, "Listens for the brightness and volume keys") { [weak self] event in
                self?.pressed(event) ?? false
            }
        }
        keysAllowed = keyTap != nil
    }

    /// Returns true if the key was meant for an external display and has been dealt with.
    private func pressed(_ event: CGEvent) -> Bool {
        guard let event = NSEvent(cgEvent: event), event.type == .systemDefined, event.subtype.rawValue == 8 else { return false }
        let code = (event.data1 & 0xFFFF_0000) >> 16, state = (event.data1 & 0xFF00) >> 8
        guard let key = [0: MediaKey.volumeUp, 1: .volumeDown, 2: .brightnessUp, 3: .brightnessDown, 7: .mute][code] else { return false }
        // Press and release belong together: both pass, or both are taken. Only the press acts.
        let isPress = state == 0x0A
        let fine = event.modifierFlags.contains([.option, .shift])
        switch key {
        case .brightnessUp, .brightnessDown:
            let pointer = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }?.displayID
            return brightnessKey(up: key == .brightnessUp, fine: fine, pointer: pointer, isPress: isPress)
        case .volumeUp, .volumeDown, .mute:
            return volumeKey(key, fine: fine, output: AudioOutput.displayWithoutVolume(), isMuted: AudioOutput.isMuted(), isPress: isPress)
        }
    }

    /// Shows where a display stands now, on the display itself.
    private func sign(_ monitor: Monitor) {
        let level = level(of: monitor)
        if level.shade > 0 || level.brightness == nil {
            sign("moon", 1 - level.shade / Level.deepest, on: monitor)
        } else {
            sign("sun.max", level.light, on: monitor)
        }
    }

    private func sign(_ symbol: String, _ fraction: Double, on monitor: Monitor) {
        guard isLive else { return }
        hud.show(symbol: symbol, fraction: fraction, on: monitor.id)
        hudExpiry?.release()
        hudExpiry = context.after(1.2) { [weak self] in self?.hud.hide() }
    }

    private func save() {
        // Losing a remembered shade is not worth interrupting the user for.
        try? store.save(settings)
    }
}
