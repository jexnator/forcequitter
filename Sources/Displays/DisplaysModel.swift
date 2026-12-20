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
        var keysAllowed = true
        var userName = "jexnator"
        /// Stands in for the backlight of the Mac's own panel. Without one, nothing is touched.
        var backlight = Backlight.none
    }

    private(set) var monitors: [Monitor] = []
    /// How much of its light the shade takes from a display. No entry means no shade.
    private(set) var shades: [CGDirectDisplayID: Double] = [:]
    private(set) var usesKeys = false
    /// One press of a brightness key moves every display at once.
    private(set) var movesTogether = false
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
            keysAllowed = fixture.keysAllowed
        } else {
            settings = store.load() ?? DisplaySettings()
            usesKeys = settings.usesKeys
            movesTogether = settings.movesTogether ?? false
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
        // A value may have been changed on the display itself. Ask again before showing numbers.
        if isOnScreen, isLive { look() }
    }

    public func stop() {
        curtain.show([:])
        hud.hide()
    }

    private func displaysChanged() {
        // A change comes as a burst of notices, and a display needs a moment before it answers.
        pendingLook?.release()
        pendingLook = context.after(0.8) { [weak self] in self?.look() }
    }

    private func look() {
        // The module may be switched off while the displays are still answering.
        Task { [weak self, engine] in
            let found = await engine.survey()
            self?.apply(found)
        }
    }

    private func apply(_ found: [Monitor]) {
        isLooking = false
        if found != monitors { monitors = found }
        // A display brings its shade back with it; one that is gone takes it along.
        let remembered = found.reduce(into: [CGDirectDisplayID: Double]()) { result, monitor in
            let amount = settings.shade(for: monitor.screen.identity)
            if amount > 0 { result[monitor.id] = amount }
        }
        if remembered != shades { shades = remembered }
        curtain.show(shades)
        armKeys()
    }

    // MARK: What the views read

    func name(of monitor: Monitor) -> String {
        if let name = fixture?.names[monitor.id] { return name }
        return NSScreen.screens.first { $0.displayID == monitor.id }?.localizedName ?? monitor.name
            ?? (monitor.screen.isBuiltin ? "Built-in display" : "Display")
    }

    /// Where a setting stands between 0 and 1.
    func fraction(_ control: Control, of monitor: Monitor) -> Double {
        guard let reading = monitors.first(where: { $0.id == monitor.id })?.readings[control] else { return 0 }
        return Double(reading.current) / Double(reading.maximum)
    }

    func shade(of monitor: Monitor) -> Double {
        shades[monitor.id] ?? 0
    }

    /// The keys are switched on, and macOS has not let Forcequitter have them.
    var keysNeedPermission: Bool { usesKeys && !keysAllowed }

    // MARK: Changes

    func set(_ control: Control, of monitor: Monitor, to fraction: Double) {
        guard let index = monitors.firstIndex(where: { $0.id == monitor.id }), let reading = monitors[index].readings[control] else { return }
        let value = Int((min(max(fraction, 0), 1) * Double(reading.maximum)).rounded())
        guard value != reading.current else { return }
        // Shown at once; the display follows as fast as it can.
        monitors[index].readings[control] = Reading(current: value, maximum: reading.maximum)
        if isLive { engine.set(control, of: monitor.id, to: value) }
    }

    /// - Parameter isFinal: False while a slider is still being dragged, so that one drag is one write to disk.
    func setShade(_ amount: Double, of monitor: Monitor, isFinal: Bool = true) {
        let amount = min(max(amount, 0), Level.deepest)
        shades[monitor.id] = amount > 0.0005 ? amount : nil
        guard isLive else { return }
        curtain.show(shades)
        settings.setShade(amount, for: monitor.screen.identity)
        if isFinal { save() }
    }

    /// A slider was let go.
    func commit() {
        if isLive { save() }
    }

    func stopDimming() {
        for monitor in monitors where shades[monitor.id] != nil { setShade(0, of: monitor) }
    }

    /// One press of a brightness key: through the display's own range first, then into the shade.
    func step(_ monitor: Monitor, up: Bool, fine: Bool = false) {
        guard let monitor = monitors.first(where: { $0.id == monitor.id }) else { return }
        if monitor.reach == .native {
            // The Mac's own panel: its backlight goes on to the next notch from where it stands now.
            guard let level = backlight.level(monitor.id) else { return }
            let next = KeyRouting.backlight(from: level, up: up, fine: fine)
            if next != level, backlight.set(monitor.id, next) { sign("sun.max", next, on: monitor) }
            return
        }
        let reading = monitor.readings[.brightness]
        let before = Level(brightness: reading?.current ?? 0, maximum: reading?.maximum ?? 0, shade: shade(of: monitor))
        let after = before.stepped(up: up, fine: fine)
        if let reading, after.brightness != before.brightness { set(.brightness, of: monitor, to: Double(after.brightness) / Double(reading.maximum)) }
        if after.shade != before.shade { setShade(after.shade, of: monitor) }
        if after.shade > 0 || reading == nil {
            sign("moon", 1 - after.shade / Level.deepest, on: monitor)
        } else {
            sign("sun.max", Double(after.brightness) / Double(max(after.maximum, 1)), on: monitor)
        }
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
        settings.movesTogether = movesTogether
        if isLive { save() }
    }

    /// One press of a brightness key, as the tap sees it.
    /// - Returns: Whether the key was dealt with here for good and must not travel on.
    func brightnessKey(up: Bool, fine: Bool = false, pointer: CGDirectDisplayID?, isPress: Bool = true) -> Bool {
        // Only asked while every display is to move: whether the Mac's own panel says where it stands.
        let reachesNative = movesTogether && monitors.filter { $0.reach == .native }.allSatisfy { backlight.level($0.id) != nil }
        guard let route = KeyRouting.brightness(under: pointer, in: monitors, together: movesTogether, reachesNative: reachesNative) else { return false }
        if isPress { route.targets.forEach { step($0, up: up, fine: fine) } }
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
            let volume: Int
            if key == .mute {
                // Displays have no mute that can be relied on. Zero and back does the same everywhere.
                // Where macOS takes the key as well, the display follows what macOS is about to do,
                // so that the two never end up one silent and one loud.
                let silences = route.passesOn ? !(isMuted ?? (reading.current == 0)) : reading.current > 0
                if silences {
                    if reading.current > 0 { muted[monitor.id] = reading.current }
                    volume = 0
                } else {
                    volume = reading.current > 0 ? reading.current : muted[monitor.id] ?? reading.maximum / 4
                    muted[monitor.id] = nil
                }
            } else {
                volume = KeyRouting.volume(from: reading.current, maximum: reading.maximum, up: key == .volumeUp, fine: fine)
            }
            set(.volume, of: monitor, to: Double(volume) / Double(reading.maximum))
            sign(volume == 0 ? "speaker.slash" : "speaker.wave.2", Double(volume) / Double(reading.maximum), on: monitor)
        }
        return !route.passesOn
    }

    // MARK: Keys

    /// Listens for the keys only while they are wanted and there is a display they could act on.
    private func armKeys() {
        guard isLive else { return }
        guard usesKeys, monitors.contains(where: { $0.reach != .native }) else {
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
