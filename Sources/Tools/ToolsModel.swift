import AppKit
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
    /// The power switches as they were before quiet sleep changed them. Their presence is what
    /// says that quiet sleep is on.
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
        var lockMicrophone: @MainActor (Bool) -> Void
        var volumes: @MainActor () -> [Volume] = { Volume.removable() }
        var eject: @MainActor (Volume) async -> Bool = { volume in
            await withCheckedContinuation { continuation in
                FileManager.default.unmountVolume(at: volume.url, options: [.allPartitionsAndEjectDisk, .withoutUI]) { error in
                    continuation.resume(returning: error == nil)
                }
            }
        }
        var isDark: @MainActor () -> Bool = { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }
        var setDark: @Sendable (Bool) async -> Bool = { await Appearance.set(dark: $0) }
        var power: @Sendable () -> PowerProfile = { PowerSettings.current() }
        var setPower: @Sendable (PowerSource, [PowerSwitch: Bool]) async -> Bool = { source, switches in
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: (try? RootAccess.send(ToolsCall.power(source: source, switches: switches)).get()) == true)
                }
            }
        }
        var bluetooth: (isAvailable: Bool, isOn: @MainActor () -> Bool?, set: @MainActor (Bool) -> Void)
            = (Bluetooth.isAvailable, { Bluetooth.isOn }, { Bluetooth.setPower($0) })
        var canTakeKeys: @MainActor () -> Bool = { Permission.accessibility.isGranted }
        var now: @MainActor () -> Date = { Date() }

        /// The world as it is.
        @MainActor static func real() -> World {
            let awake = Awake(), microphone = MicLock(SystemMicrophones())
            return World(hold: { awake.hold(display: $0) }, release: { awake.release() },
                         lockMicrophone: { $0 ? microphone.engage() : microphone.release() })
        }
    }

    private(set) var isAwake = false
    /// When keeping awake ends by itself; nil while it has no end.
    private(set) var awakeUntil: Date?
    private(set) var keepsDisplay = false
    private(set) var isMicLocked = false
    private(set) var isCleaning = false
    private(set) var volumes: [Volume] = []
    private(set) var isEjecting = false
    private(set) var isDark = false
    private(set) var isQuiet = false
    private(set) var guardsBluetooth = false
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<ToolSettings>
    @ObservationIgnored private var settings = ToolSettings()
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored let greeting: String
    @ObservationIgnored private var awakeEnd: Hold?
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private var bluetoothWatch: Hold?
    /// Bluetooth was on when the Mac went to sleep and is to come back with it.
    @ObservationIgnored private var bluetoothWasOn = false
    @ObservationIgnored private var cleaning: CleanMode?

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
        guardsBluetooth = settings.guardsBluetooth && world.bluetooth.isAvailable
        isQuiet = settings.powerBefore != nil
    }

    // MARK: Lifecycle

    public func start() {
        // A rule from the last launch that has to hold again.
        if guardsBluetooth { watchSleep() }
    }

    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            noticeEnd?.release()
            return notice = nil
        }
        volumes = world.volumes()
        isDark = world.isDark()
    }

    /// Ends what only lasts while Forcequitter looks after it. What the user set for good, like
    /// quiet sleep, is a setting of the Mac and stays until it is switched off.
    public func stop() {
        stayAwake(false)
        lockMicrophone(false)
        cleaning?.end()
    }

    // MARK: Keep awake

    /// - Parameter minutes: How long; nil for no end.
    func stayAwake(_ isOn: Bool, minutes: Int? = nil) {
        awakeEnd?.release()
        awakeEnd = nil
        world.release()
        isAwake = false
        awakeUntil = nil
        guard isOn else { return }
        guard world.hold(keepsDisplay) else {
            return show(Headline(title: "macOS did not allow that.", detail: "The Mac will sleep as usual.", isAlert: true))
        }
        isAwake = true
        if let minutes {
            awakeUntil = world.now().addingTimeInterval(Double(minutes) * 60)
            awakeEnd = context.after(Double(minutes) * 60) { [weak self] in self?.stayAwake(false) }
        }
    }

    func setKeepsDisplay(_ isOn: Bool) {
        keepsDisplay = isOn
        settings.keepsDisplay = isOn
        save()
        // The assertion is of another kind; hold the new one for the time that is left.
        guard isAwake else { return }
        let left = awakeUntil.map { max(Int($0.timeIntervalSince(world.now()) / 60), 1) }
        stayAwake(true, minutes: left)
    }

    // MARK: Microphone

    func lockMicrophone(_ isOn: Bool) {
        guard isOn != isMicLocked else { return }
        world.lockMicrophone(isOn)
        isMicLocked = isOn
    }

    // MARK: Clean mode

    /// Locks keyboard and trackpad so they can be wiped. Both Command keys held down unlock, and
    /// so does the clock after a minute and a half.
    func startCleaning() {
        guard !isCleaning else { return }
        guard world.canTakeKeys() else {
            Permission.accessibility.request()
            return show(Headline(title: "Clean mode needs Accessibility.", detail: "Allow Forcequitter under Privacy & Security, then start it again.", isAlert: true))
        }
        let until = world.now().addingTimeInterval(CleanMode.limit)
        guard let mode = CleanMode(context: context, until: until, onEnd: { [weak self] in
            self?.isCleaning = false
            self?.cleaning = nil
        }) else {
            return show(Headline(title: "macOS did not hand over the keys.", detail: "Check Accessibility under Privacy & Security.", isAlert: true))
        }
        cleaning = mode
        isCleaning = true
    }

    // MARK: Volumes

    func ejectAll() {
        let targets = world.volumes()
        guard !targets.isEmpty, !isEjecting else { return }
        isEjecting = true
        Task {
            var stuck: [String] = []
            for volume in targets where await !world.eject(volume) { stuck.append(volume.name) }
            isEjecting = false
            volumes = world.volumes()
            if stuck.isEmpty {
                show(Headline(title: targets.count == 1 ? "\(targets[0].name) is out." : "\(targets.count) volumes are out."))
            } else {
                show(Headline(title: stuck.count == 1 ? "\(stuck[0]) is still in use." : "\(stuck.count) volumes are still in use.",
                              detail: "Something has files open on \(stuck.count == 1 ? "it" : "them").", isAlert: true))
            }
        }
    }

    // MARK: Appearance

    func setDark(_ isOn: Bool) {
        isDark = isOn
        Task { [world] in
            guard await !world.setDark(isOn) else { return }
            isDark = world.isDark()
            show(Headline(title: "macOS did not let that through.", detail: "Allow Forcequitter to control System Events under Privacy & Security › Automation.", isAlert: true))
        }
    }

    // MARK: Sleep

    /// Switches off what wakes a sleeping Mac on its own: Power Nap, network keep-alive, wake for
    /// network access. What was set before is remembered and put back when quiet sleep ends.
    func setQuiet(_ isOn: Bool) {
        guard isOn != isQuiet else { return }
        guard context.host.root == .on else {
            return show(Headline(title: "Quiet sleep needs root access.", detail: "Sleep settings belong to the Mac, not to you. Unlock root access at the top right.", isAlert: true))
        }
        isQuiet = isOn
        Task { [world] in
            let wanted: PowerProfile
            if isOn {
                let before = world.power()
                settings.powerBefore = before
                wanted = before.mapValues { switches in switches.mapValues { _ in false } }
            } else {
                wanted = settings.powerBefore ?? [:]
                settings.powerBefore = nil
            }
            save()
            var failed = false
            for (source, switches) in wanted where await !world.setPower(source, switches) { failed = true }
            guard failed else { return }
            // Nothing half done: what could not be set is reported, and the switch shows the truth.
            if isOn { settings.powerBefore = nil }
            save()
            isQuiet = settings.powerBefore != nil
            show(Headline(title: "The helper did not answer.", detail: "Turn root access off and on again.", isAlert: true))
        }
    }

    func setGuardsBluetooth(_ isOn: Bool) {
        guard world.bluetooth.isAvailable, isOn != guardsBluetooth else { return }
        guardsBluetooth = isOn
        settings.guardsBluetooth = isOn
        save()
        if isOn {
            // The first look at Bluetooth makes macOS ask for permission. That has to happen now,
            // while the user is here, and not at the moment the Mac goes to sleep.
            _ = world.bluetooth.isOn()
            watchSleep()
        } else {
            bluetoothWatch?.release()
            bluetoothWatch = nil
        }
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
        bluetoothWasOn = world.bluetooth.isOn() == true
        if bluetoothWasOn { world.bluetooth.set(false) }
    }

    func macDidWake() {
        if bluetoothWasOn { world.bluetooth.set(true) }
        bluetoothWasOn = false
    }

    // MARK: Internals

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeEnd?.release()
        noticeEnd = context.after(notice.isAlert ? 8 : 5) { [weak self] in self?.notice = nil }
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
