import AppKit
import Carbon.HIToolbox
import ForcequitterKit
import Hardware
import ModuleKit
import Observation
import ToolsCore

/// What the module remembers between launches.
struct ToolSettings: Codable, Equatable, Sendable {
    /// Keeping awake also keeps the display on.
    var keepsDisplay = false
    /// Bluetooth is switched off while the Mac sleeps.
    var guardsBluetooth = false
    /// Bluetooth was switched off for the night and nobody has switched it on again yet.
    var owesBluetooth: Bool?
    /// The power switches as they were before quiet sleep changed them.
    var powerBefore: PowerProfile?
}

/// State and behaviour behind the small tools.
@MainActor
@Observable
public final class ToolsModel {
    /// Everything the tools touch outside of the app. Replaced in previews and tests.
    struct World {
        var hold: @MainActor (_ display: Bool) -> Bool
        var release: @MainActor () -> Void
        var hasLid = Awake.hasLid
        /// What keeping awake can be tied to right now.
        var companions: @MainActor () -> [Companion] = { Companion.running() }
        /// Calls back once a process has ended. Returns the way to stop waiting for it.
        var onEnd: @MainActor (pid_t, @escaping @MainActor () -> Void) -> @MainActor () -> Void = { pid, onEnd in
            let ending = Ending(of: pid, onEnd)
            return { ending.cancel() }
        }
        /// Covers the desktop of every display. Returns the way to uncover it.
        var cover: @MainActor () -> @MainActor () -> Void = {
            let backdrop = Backdrop()
            return { backdrop.end() }
        }
        var volumes: @MainActor () -> [Volume] = { Volume.removable() }
        var eject: @Sendable (Volume) async -> Bool = { await $0.eject() }
        /// Who has something open on it.
        var users: @MainActor (Volume) async -> [Patron] = { volume in
            let pids = await background { volume.users() }
            var seen: Set<pid_t> = [getpid()]
            return pids.compactMap(Patron.init(of:)).filter { seen.insert($0.id).inserted }
        }
        var quit: @MainActor (Patron) -> Void = { NSRunningApplication(processIdentifier: $0.id)?.terminate() }
        var isDark: @MainActor () -> Bool = { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }
        var setDark: @Sendable (Bool) async -> Bool = { await Appearance.set(dark: $0) }
        /// Calls back when a volume comes or goes, and when macOS turns light or dark. Returns the
        /// way to stop listening.
        var watch: @MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void = { onChange in
            let workspace = NSWorkspace.shared.notificationCenter, distributed = DistributedNotificationCenter.default()
            let volumes = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification].map { name in
                workspace.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { onChange() } }
            }
            let look = distributed.addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onChange() }
            }
            return {
                volumes.forEach(workspace.removeObserver)
                distributed.removeObserver(look)
            }
        }
        var power: @Sendable () async -> PowerProfile = { await background { PowerSettings.current() } }
        var setPower: @Sendable (PowerSource, [PowerSwitch: Bool]) async -> Bool = { await HelperLine.ask(ToolsCall.power(source: $0, switches: $1)) == true }
        var bluetooth = BluetoothSwitch.system
        var canTakeKeys: @MainActor () -> Bool = { Permission.accessibility.isGranted }
        var askForKeys: @MainActor () -> Void = { Permission.accessibility.request() }
        /// A password field has the keys to itself: macOS then hands them to nobody else.
        var keysAreSecret: @MainActor () -> Bool = { IsSecureEventInputEnabled() }
        var openSettings: @MainActor (_ page: String) -> Void = { SystemSettings.open($0) }
        var now: @MainActor () -> Date = { Date() }

        /// The world as it is.
        @MainActor static func real() -> World {
            let awake = Awake()
            return World(hold: { awake.hold(display: $0) }, release: { awake.release() })
        }
    }

    /// How long the Mac is kept awake.
    enum Span: Equatable, Sendable {
        case forever
        case minutes(Int, until: Date)
        case companion(Companion)
    }

    /// Nil while the Mac may fall asleep as it likes.
    private(set) var span: Span?
    private(set) var keepsDisplay = false
    /// What keeping awake can be tied to, while the list of it is unfolded.
    private(set) var companions: [Companion]?
    private(set) var isPresenting = false
    private(set) var isCleaning = false
    private(set) var volumes: [Volume] = []
    private(set) var isEjecting = false
    private(set) var isDark = false
    private(set) var isQuiet = false
    private(set) var guardsBluetooth = false
    /// What keeps the Bluetooth switch out of reach. Nil if nothing does.
    private(set) var bluetoothHurdle: BluetoothSwitch.Hurdle?

    @ObservationIgnored let world: World
    @ObservationIgnored let context: ModuleContext
    @ObservationIgnored private let store: Store<ToolSettings>
    @ObservationIgnored private var settings = ToolSettings()
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored let greeting: String
    @ObservationIgnored private var awakeEnd: Hold?
    @ObservationIgnored private var backdrop: Hold?
    @ObservationIgnored private var watching: Hold?
    @ObservationIgnored private var quitting: Hold?
    @ObservationIgnored private var bluetoothWatch: Hold?
    @ObservationIgnored private var cleaning: CleanMode?
    /// The apps that were asked to quit so that a volume can go.
    @ObservationIgnored private var awaited: Set<pid_t> = []
    @ObservationIgnored private var isSettingPower = false

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: .real(), isLive: true)
    }

    init(context: ModuleContext, world: World, isLive: Bool, userName: String? = nil) {
        self.context = context
        self.world = world
        self.isLive = isLive
        store = Store(file: context.directory.appending(path: "tools.json"))
        let name = userName ?? NSFullUserName().split(separator: " ").first.map(String.init)
        greeting = name.map { "What do you need, \($0)?" } ?? "What do you need?"
        if isLive { settings = store.load() ?? ToolSettings() }
        keepsDisplay = settings.keepsDisplay
        guardsBluetooth = settings.guardsBluetooth && world.bluetooth.hurdle() == nil
        isQuiet = settings.powerBefore != nil
    }

    // MARK: Lifecycle

    public func start() {
        context.shortcut("tools.awake", "Keep awake", icon: .symbol("cup.and.saucer")) { [weak self] in self?.toggleAwake() }
        context.shortcut("tools.present", "Present", icon: .symbol(Self.presentSymbol)) { [weak self] in self.map { $0.present(!$0.isPresenting) } }
        context.shortcut("tools.clean", "Clean mode", icon: .symbol("keyboard")) { [weak self] in self?.startCleaning() }
        context.shortcut("tools.eject", "Eject all", icon: .symbol("eject")) { [weak self] in self?.ejectAll() }
        context.shortcut("tools.dark", "Light or dark", icon: .symbol("circle.lefthalf.filled")) { [weak self] in self.map { $0.setDark(!$0.world.isDark()) } }
        // The Mac was cut off in its sleep: what was switched off for the night comes back now.
        if settings.owesBluetooth == true { macDidWake() }
        // A rule from the last launch that has to hold again.
        if guardsBluetooth { watchSleep() }
        // Quiet sleep is a setting of the Mac, which anybody can have changed since.
        if isQuiet { lookAtPower() }
    }

    public func attention(_ isOnScreen: Bool) {
        watching?.release()
        watching = nil
        guard isOnScreen else {
            companions = nil
            return
        }
        look()
        let stop = world.watch { [weak self] in self?.look() }
        watching = context.hold("Follows the volumes") { stop() }
        lookAtPower()
    }

    private func look() {
        volumes = world.volumes()
        isDark = world.isDark()
        bluetoothHurdle = world.bluetooth.hurdle()
    }

    /// Ends what only lasts while Forcequitter looks after it. What the user set for good, like
    /// quiet sleep, is a setting of the Mac and stays until it is switched off.
    public func stop() {
        letSleep()
        present(false)
        cleaning?.end()
    }

    // MARK: Keep awake

    var isAwake: Bool { span != nil }

    /// - Parameter minutes: How long; nil for no end.
    func stayAwake(minutes: Int? = nil) {
        keep(minutes.map { .minutes($0, until: world.now().addingTimeInterval(Double($0) * 60)) } ?? .forever)
    }

    /// For as long as an app is open or a command runs.
    func stayAwake(with companion: Companion) {
        companions = nil
        keep(.companion(companion))
    }

    func letSleep() {
        awakeEnd?.release()
        awakeEnd = nil
        span = nil
        hold()
    }

    /// From any app, with keys: says what it did, since there is no switch to look at.
    private func toggleAwake() {
        if isAwake {
            letSleep()
            tell(Headline(title: "This Mac may sleep again."))
        } else {
            stayAwake()
            if isAwake { tell(Headline(title: "This Mac stays awake.", detail: "Until you switch it off.")) }
        }
    }

    private func keep(_ span: Span) {
        awakeEnd?.release()
        awakeEnd = nil
        self.span = span
        guard hold() else {
            self.span = nil
            return tell(Headline(title: "macOS did not allow that.", detail: "This Mac will sleep as usual.", isAlert: true))
        }
        switch span {
        case .forever:
            break
        case .minutes(let minutes, _):
            awakeEnd = context.after(Double(minutes) * 60, countsSleep: true) { [weak self] in self?.letSleep() }
        case .companion(let companion):
            let stop = world.onEnd(companion.id) { [weak self] in self?.ended(companion) }
            awakeEnd = context.hold("Waits until \(companion.end)") { stop() }
        }
    }

    private func ended(_ companion: Companion) {
        letSleep()
        let after = companion.since.map { "After \(Companion.span(world.now().timeIntervalSince($0))). " } ?? ""
        tell(Headline(title: companion.isApp ? "\(companion.name) has quit." : "\(companion.name) is done.", detail: after + "This Mac may sleep again."))
    }

    /// One assertion for everything that keeps this Mac on. It covers the display as soon as
    /// anything asks for that.
    @discardableResult
    private func hold() -> Bool {
        guard isAwake || isPresenting else {
            world.release()
            return true
        }
        return world.hold(isPresenting || keepsDisplay)
    }

    func setKeepsDisplay(_ isOn: Bool) {
        keepsDisplay = isOn
        settings.keepsDisplay = isOn
        save()
        if isAwake { hold() }
    }

    /// Unfolds what keeping awake can be tied to, as it is right now.
    func toggleCompanions() {
        companions = companions == nil ? world.companions() : nil
    }

    // MARK: Presenting

    static let presentSymbol = "rectangle.inset.filled.and.person.filled"

    /// Covers the desktop and keeps the display on. Whether notifications show meanwhile is a
    /// setting of macOS that no app can change: it leads there instead of claiming anything.
    func present(_ isOn: Bool) {
        guard isOn != isPresenting else { return }
        isPresenting = isOn
        backdrop?.release()
        backdrop = nil
        hold()
        guard isOn else { return }
        let uncover = world.cover()
        backdrop = context.hold("Covers the desktop") { uncover() }
        tell(Headline(title: "The desktop is covered.", detail: "Notifications are a setting of macOS.",
                      offer: Headline.Offer("Open that setting") { [world] in world.openSettings("com.apple.Notifications-Settings.extension") }))
    }

    // MARK: Clean mode

    /// Locks keyboard and trackpad so that they can be wiped.
    func startCleaning() {
        guard !isCleaning else { return }
        guard world.canTakeKeys() else {
            world.askForKeys()
            return tell(Headline(title: "Clean mode needs Accessibility.", detail: "Allow Forcequitter there, then start it again.", isAlert: true))
        }
        guard !world.keysAreSecret() else {
            return tell(Headline(title: "A password field has the keys.", detail: "Click somewhere else first. macOS hands them to nobody meanwhile.", isAlert: true))
        }
        context.host.dismiss()
        guard let mode = CleanMode(context: context, onEnd: { [weak self] in
            self?.isCleaning = false
            self?.cleaning = nil
        }) else {
            return tell(Headline(title: "macOS did not hand over the keys.", detail: "Check Accessibility under Privacy & Security.", isAlert: true))
        }
        cleaning = mode
        isCleaning = true
    }

    // MARK: Volumes

    func ejectAll() {
        let all = world.volumes()
        if all.isEmpty { return tell(Headline(title: "There is nothing to eject.")) }
        eject(all)
    }

    func eject(_ targets: [Volume]) {
        guard !targets.isEmpty, !isEjecting else { return }
        isEjecting = true
        quitting?.release()
        Task {
            await Volume.eject(targets, by: world.eject)
            volumes = world.volumes()
            let left = volumes.filter(targets.contains)
            var users: [Patron] = []
            for volume in left { users += await world.users(volume).filter { user in !users.contains { $0.id == user.id } } }
            isEjecting = false
            if left.isEmpty {
                tell(Headline(title: targets.count == 1 ? "\(targets[0].name) is ejected." : "\(targets.count) volumes are ejected."))
            } else {
                tellStuck(left, users)
            }
        }
    }

    /// Names who stands in the way, and offers to have them quit.
    private func tellStuck(_ volumes: [Volume], _ users: [Patron]) {
        let names = users.map(\.name).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let apps = users.filter { $0.isApp && $0.path != Self.finder }
        let offer = Headline.Offer(apps.count == 1 ? "Quit \(apps[0].name)" : "Quit them") { [weak self] in self?.quit(apps, thenEject: volumes) }
        tell(Headline(title: "\(volumes.map(\.name).spoken) \(volumes.count == 1 ? "is" : "are") still in use.",
                      detail: "\(names.isEmpty ? "Something" : names.spoken) \(names.count > 1 ? "have" : "has") files open there.", isAlert: true,
                      offer: apps.isEmpty ? nil : offer))
    }

    /// The Finder is always there, and starts again right away.
    private static let finder = "/System/Library/CoreServices/Finder.app"

    /// Asks whoever holds a volume to quit, and ejects it once they have. An app that asks about
    /// unsaved changes first gets its time, and one that stays is left alone.
    private func quit(_ apps: [Patron], thenEject targets: [Volume]) {
        quitting?.release()
        awaited = Set(apps.map(\.id))
        let stops = apps.map { app in
            world.onEnd(app.id) { [weak self] in
                guard let self else { return }
                awaited.remove(app.id)
                if awaited.isEmpty { eject(targets) }
            }
        }
        let limit = context.after(60) { [weak self] in self?.quitting?.release() }
        quitting = context.hold("Waits until \(apps.map(\.name).spoken) quit\(apps.count == 1 ? "s" : "")") {
            stops.forEach { $0() }
            limit.release()
        }
        apps.forEach(world.quit)
    }

    // MARK: Appearance

    func setDark(_ isOn: Bool) {
        isDark = isOn
        Task { [world] in
            guard await !world.setDark(isOn) else { return }
            isDark = world.isDark()
            tell(Headline(title: "macOS did not let that through.", detail: "Allow Forcequitter to control System Events.", isAlert: true,
                          offer: Headline.Offer("Open that setting") { world.openSettings("com.apple.preference.security?Privacy_Automation") }))
        }
    }

    // MARK: Sleep

    /// Switches off what wakes a sleeping Mac on its own: Power Nap, network keep-alive, wake for
    /// network access. What was set before is remembered and put back when quiet sleep ends.
    func setQuiet(_ isOn: Bool) {
        guard isOn != isQuiet, !isSettingPower else { return }
        guard context.host.root == .on else {
            return tell(Headline(title: "Quiet sleep takes root access.", detail: "It is a setting of the Mac.", isAlert: true,
                                 offer: context.host.unlock { [weak self] in self?.setQuiet(isOn) }))
        }
        isSettingPower = true
        isQuiet = isOn
        context.host.finish { [self] in
            let found = await world.power(), before = settings.powerBefore
            // On record before anything is changed. A switch that is off because of an earlier
            // round counts as it was before that one.
            if isOn, !found.isQuiet { remember(before.map(found.joined) ?? found) }
            let didWork = await set(isOn ? found.silenced : before ?? found.factory)
            if isOn, !didWork {
                // Half of it is worse than none.
                _ = await set(found)
                remember(before)
            } else if !isOn, didWork {
                remember(nil)
            }
            isSettingPower = false
            take(await world.power())
            if !didWork { tell(Headline(title: "This Mac sleeps as before.", detail: "The helper did not answer. Turn root access off and on again.", isAlert: true)) }
        }
    }

    private func set(_ profile: PowerProfile) async -> Bool {
        var didWork = !profile.isEmpty
        for (source, switches) in profile where await !world.setPower(source, switches) { didWork = false }
        return didWork
    }

    private func remember(_ profile: PowerProfile?) {
        settings.powerBefore = profile
        save()
    }

    /// How things really stand, since the switches can be set elsewhere as well.
    private func lookAtPower() {
        Task { [weak self, world] in
            let power = await world.power()
            self?.take(power)
        }
    }

    private func take(_ power: PowerProfile) {
        if !isSettingPower, !power.isEmpty { isQuiet = power.isQuiet }
    }

    func setGuardsBluetooth(_ isOn: Bool) {
        guard isOn != guardsBluetooth, world.bluetooth.hurdle() != .missing else { return }
        guard isOn else {
            keepGuard(false)
            bluetoothWatch?.release()
            bluetoothWatch = nil
            return
        }
        // The first time, macOS asks for permission. That has to happen now, while the user is
        // here, and not at the moment the Mac goes to sleep.
        Task { [weak self, world] in
            await world.bluetooth.ask()
            guard let self else { return }
            bluetoothHurdle = world.bluetooth.hurdle()
            switch bluetoothHurdle {
            case nil:
                keepGuard(true)
                watchSleep()
            case .refused: tell(BluetoothSwitch.refusal)
            case .missing, .unasked: break
            }
        }
    }

    private func keepGuard(_ isOn: Bool) {
        guardsBluetooth = isOn
        settings.guardsBluetooth = isOn
        save()
    }

    /// macOS says when it goes to sleep and when it is back. Nothing runs in between.
    private func watchSleep() {
        guard bluetoothWatch == nil, isLive else { return }
        let center = NSWorkspace.shared.notificationCenter
        let asleep = center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.macWillSleep() }
        }
        let awake = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.macDidWake() }
        }
        bluetoothWatch = context.hold("Switches Bluetooth off while the Mac sleeps") {
            center.removeObserver(asleep)
            center.removeObserver(awake)
        }
    }

    func macWillSleep() {
        guard world.bluetooth.isOn() == true else { return }
        // On record first: a battery that runs empty in the night must not leave it off for good.
        settings.owesBluetooth = true
        save()
        world.bluetooth.set(false)
    }

    func macDidWake() {
        guard settings.owesBluetooth == true else { return }
        world.bluetooth.set(true)
        settings.owesBluetooth = nil
        save()
    }

    // MARK: Internals

    private func tell(_ headline: Headline) {
        context.host.announce(headline)
    }

    private func save() {
        guard isLive else { return }
        try? store.save(settings)
    }
}

/// The appearance of macOS. There is no call for it; System Events is the documented way to ask.
enum Appearance {
    static func script(dark: Bool) -> String {
        "tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark)"
    }

    /// False if macOS did not let the request through, which is the case until the user has
    /// allowed Forcequitter to control System Events.
    static func set(dark: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script(dark: dark)]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch { continuation.resume(returning: false) }
        }
    }
}
