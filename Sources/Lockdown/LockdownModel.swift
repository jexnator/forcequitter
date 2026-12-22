import AppKit
import ForcequitterKit
import Hardware
import LocalAuthentication
import LockdownCore
import ModuleKit
import Observation
import SoundCore
import ToolsCore

/// An app that can be put on the list of what a lockdown quits.
struct LockApp: Identifiable, Equatable, Sendable {
    /// Bundle identifier.
    let id: String
    let name: String
    let path: String
}

/// What sealing off changed, so that lifting it puts exactly that back, and what it could not
/// do.
struct Seal: Codable, Equatable, Sendable {
    /// A part of the network that stayed open.
    enum Gap: String, Codable, Sendable {
        case network, wifi
    }

    var isBlocked = false
    var wifiWasOn = false
    var bluetoothWasOn = false
    /// Something was ejected and has to be plugged in or connected again.
    var ejected: Bool?
    var gaps: [Gap]?
    /// The names of the volumes that could not be ejected.
    var stuck: [String]?
    /// The start of the Mac it happened in: a restart takes the network block down.
    var boot: String?

    mutating func miss(_ gap: Gap) {
        if gaps?.contains(gap) != true { gaps = (gaps ?? []) + [gap] }
    }
}

/// What the module remembers between launches.
struct LockdownSettings: Codable, Equatable, Sendable {
    var locksScreen = true
    var mutes = true
    var clearsClipboard = true
    /// Bundle identifiers of the apps a lockdown quits.
    var quits: [String] = []
    var blocksNetwork = true
    var switchesWifiOff = true
    var switchesBluetoothOff = true
    var ejects = true
    /// Present while the Mac is sealed off. It outlives the app on purpose.
    var seal: Seal?
    /// What a lockdown silenced and nobody has turned on again since.
    var hush: Hush?
}

/// State and behaviour behind Lockdown: one move for the moment the Mac has to be shut tight.
@MainActor
@Observable
public final class LockdownModel {
    /// One of the things a lockdown does, as a switch.
    enum Step: String, CaseIterable, Sendable {
        case locksScreen, mutes, clearsClipboard, blocksNetwork, switchesWifiOff, switchesBluetoothOff, ejects

        /// Belongs to sealing off only.
        var isHard: Bool { [.blocksNetwork, .switchesWifiOff, .switchesBluetoothOff, .ejects].contains(self) }
    }

    /// Everything a lockdown touches outside of the app. Replaced in previews and tests.
    struct World {
        var lockScreen: @MainActor () -> Void = {
            // Where the direct call is gone, the display is put to sleep, which locks wherever a
            // password is asked for right away.
            if !ScreenLock.lock() { _ = Tool.run("/usr/bin/pmset", ["displaysleepnow"]) }
        }
        /// Calls back each time somebody unlocks the screen. Returns the way to stop listening.
        var onUnlock: @MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void = { back in
            let center = DistributedNotificationCenter.default()
            let token = center.addObserver(forName: ScreenLock.unlocked, object: nil, queue: .main) { _ in MainActor.assumeIsolated { back() } }
            return { center.removeObserver(token) }
        }
        var system: any SoundSystem = SystemSound()
        var display: DisplaySound = .system
        var clearClipboard: @MainActor () -> Void = { NSPasteboard.general.clearContents() }
        /// The apps that are open.
        var apps: @MainActor () -> [LockApp] = {
            NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.activationPolicy == .regular, app != .current, let id = app.bundleIdentifier, let path = app.bundleURL?.path else { return nil }
                return LockApp(id: id, name: app.localizedName ?? id, path: path)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        /// An app on the list that is not open right now. Nil if it is no longer on this Mac.
        var app: @MainActor (_ id: String) -> LockApp? = { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { LockApp(id: id, name: FileManager.default.displayName(atPath: $0.path), path: $0.path) }
        }
        var quit: @MainActor (_ ids: [String], _ byForce: Bool) -> Void = { ids, byForce in
            for app in NSWorkspace.shared.runningApplications where ids.contains(app.bundleIdentifier ?? "") {
                _ = byForce ? app.forceTerminate() : app.terminate()
            }
        }
        var volumes: @MainActor () -> [Volume] = { Volume.removable() }
        var eject: @Sendable (Volume) async -> Bool = { await $0.eject() }
        /// Without root access the app itself flips the switch, which macOS allows unless an
        /// administrator has forbidden it.
        var wifi: @Sendable () async -> Bool? = { await background { Radio().isOn } }
        var setWifi: @Sendable (_ isOn: Bool, _ hasRoot: Bool) async -> Bool = { isOn, hasRoot in
            hasRoot ? await HelperLine.ask(LockdownCall.wifi(isOn))?.wifi == isOn : await background { Radio().set(isOn) }
        }
        var bluetooth = BluetoothSwitch.system
        /// The password could no longer be typed without Bluetooth.
        var needsBluetooth: @MainActor () -> Bool = { Keyboards.needBluetooth }
        var helper: @Sendable (LockdownCall) async -> LockdownCall.Reply? = { await HelperLine.ask($0) }
        var boot: @MainActor () -> String = { Boot.session }
        /// The owner of the Mac proves it is them: Touch ID, Apple Watch or the password.
        var authenticate: @MainActor (_ reason: String) async -> Bool = { reason in
            await withCheckedContinuation { continuation in
                LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { isOwner, _ in continuation.resume(returning: isOwner) }
            }
        }
    }

    static let lockKeys = "lockdown.lock", sealKeys = "lockdown.seal"

    private(set) var settings = LockdownSettings()
    /// What a lockdown can quit: first what is on the list, also if it is closed, then what is open.
    private(set) var apps: [LockApp] = []
    private(set) var isBusy = false
    /// Bluetooth has to stay on, or nobody could type the password any more.
    private(set) var needsBluetooth = false
    /// What keeps the Bluetooth switch out of reach. Nil if nothing does.
    private(set) var bluetoothHurdle: BluetoothSwitch.Hurdle?
    /// What would be ejected right now.
    private(set) var volumes: [String] = []
    /// The list of apps is unfolded.
    var showsApps = false
    /// A microphone is still silent because of a lockdown. macOS itself shows that nowhere.
    private(set) var keepsMicrophonesSilent = false

    @ObservationIgnored let world: World
    @ObservationIgnored let context: ModuleContext
    @ObservationIgnored private let store: Store<LockdownSettings>
    @ObservationIgnored private let isLive: Bool
    /// The screen was locked here and nobody has unlocked it since.
    @ObservationIgnored private var isAway = false
    @ObservationIgnored private var returning: Hold?
    @ObservationIgnored private var watching: Hold?
    @ObservationIgnored private var listening: Hold?

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World(), isLive: true)
    }

    init(context: ModuleContext, world: World, isLive: Bool) {
        self.context = context
        self.world = world
        self.isLive = isLive
        store = Store(file: context.directory.appending(path: "lockdown.json"))
        if isLive { settings = store.load() ?? LockdownSettings() }
    }

    // MARK: Lifecycle

    public func start() {
        context.shortcut(Self.lockKeys, "Lock down", icon: .symbol("lock"), fallback: .controlOption(37, "L", command: true)) { [weak self] in self?.lock() }
        context.shortcut(Self.sealKeys, "Seal this Mac off", icon: .symbol("lock.shield")) { [weak self] in self?.seal() }
        followSound()
        if isSealed {
            keepWatch()
            Task { await check() }
        }
    }

    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else { return }
        // Whoever looks at the page is back, also if macOS did not say so.
        isAway = false
        lookAtBluetooth()
        volumes = world.volumes().map(\.name)
        let chosen = settings.quits.compactMap(world.app)
        apps = chosen + world.apps().filter { app in !chosen.contains { $0.id == app.id } }
        followSound()
        if isSealed { Task { await check() } }
    }

    /// A lockdown is not lifted by switching the module off or quitting the app: that would be
    /// the easy way around it. What is in force stays until it is lifted by its owner.
    public func stop() {}

    // MARK: Settings

    var isSealed: Bool { settings.seal != nil }

    func does(_ step: Step) -> Bool {
        switch step {
        case .locksScreen: settings.locksScreen
        case .mutes: settings.mutes
        case .clearsClipboard: settings.clearsClipboard
        case .blocksNetwork: settings.blocksNetwork
        case .switchesWifiOff: settings.switchesWifiOff
        case .switchesBluetoothOff: settings.switchesBluetoothOff && bluetoothHurdle == nil && !needsBluetooth
        case .ejects: settings.ejects
        }
    }

    func set(_ step: Step, _ isOn: Bool) {
        switch step {
        case .locksScreen: settings.locksScreen = isOn
        case .mutes: settings.mutes = isOn
        case .clearsClipboard: settings.clearsClipboard = isOn
        case .blocksNetwork: settings.blocksNetwork = isOn
        case .switchesWifiOff: settings.switchesWifiOff = isOn
        case .switchesBluetoothOff:
            settings.switchesBluetoothOff = isOn
            if isOn { askForBluetooth() }
        case .ejects: settings.ejects = isOn
        }
        save()
    }

    private func lookAtBluetooth() {
        needsBluetooth = world.needsBluetooth()
        bluetoothHurdle = world.bluetooth.hurdle()
    }

    /// macOS lets nobody at Bluetooth without the user's yes. It is asked for here, while they are
    /// looking, and never while sealing off: the question would wait behind the locked screen, and
    /// the rest of the lockdown with it.
    private func askForBluetooth() {
        Task { [weak self, world] in
            await world.bluetooth.ask()
            guard let self else { return }
            lookAtBluetooth()
            if bluetoothHurdle == .refused { tell(BluetoothSwitch.refusal) }
        }
    }

    func quits(_ app: LockApp) -> Bool {
        settings.quits.contains(app.id)
    }

    func setQuits(_ app: LockApp, _ isOn: Bool) {
        settings.quits.removeAll { $0 == app.id }
        if isOn { settings.quits.append(app.id) }
        save()
    }

    // MARK: Locking down

    /// What can be done at once: nobody gets in.
    func lock() {
        shut()
        guard !isAway else { return }
        if settings.hush == nil {
            tell(Headline(title: "Locked down, except the screen.", detail: "Locking the screen is switched off here."))
        } else {
            greet()
        }
    }

    /// The screen goes first. Everything after it happens behind the locked screen, however long
    /// it takes.
    private func shut() {
        context.host.dismiss()
        if settings.locksScreen {
            world.lockScreen()
            isAway = true
            awaitReturn()
        }
        if settings.mutes { silence() }
        if settings.clearsClipboard { world.clearClipboard() }
        if !settings.quits.isEmpty {
            let ids = settings.quits
            world.quit(ids, false)
            // Whatever is still there after a moment, e.g. behind a "Save changes?" sheet, goes.
            context.after(2) { [world] in world.quit(ids, true) }
        }
    }

    /// Cuts the Mac off as well: nothing gets out. Stays in force until `lift`.
    func seal() {
        guard !isBusy, !isSealed else { return }
        isBusy = true
        lookAtBluetooth()
        settings.seal = Seal(boot: world.boot())
        save()
        shut()
        let volumes = settings.ejects ? world.volumes() : []
        context.host.finish { [self] in
            // A network share can only be let go of while its server still answers, so this starts
            // first. Nothing waits for it.
            let ejecting = Task { await eject(volumes) }
            let hasRoot = context.host.root == .on
            if settings.blocksNetwork { await block() }
            if settings.switchesWifiOff, await world.wifi() == true {
                note { $0.wifiWasOn = true }
                if !(await world.setWifi(false, hasRoot)) { note { $0.miss(.wifi) } }
            }
            if does(.switchesBluetoothOff), world.bluetooth.isOn() == true {
                note { $0.bluetoothWasOn = true }
                world.bluetooth.set(false)
            }
            isBusy = false
            keepWatch()
            if !isAway { greet() }
            await ejecting.value
        }
    }

    private func eject(_ targets: [Volume]) async {
        guard !targets.isEmpty else { return }
        await Volume.eject(targets, by: world.eject)
        // A share is out of reach as soon as the network is.
        let left = world.volumes().filter { targets.contains($0) && !($0.isShare && settings.seal?.isBlocked == true) }
        note {
            $0.stuck = left.map(\.name)
            $0.ejected = left.count < targets.count
        }
        if isSealed, !left.isEmpty, !isAway { tell(state) }
    }

    /// Cuts every network. On record before it is done: whatever becomes of the app in between,
    /// nobody is left with a block that nothing knows of.
    private func block() async {
        let boot = world.boot()
        note {
            $0.isBlocked = true
            $0.boot = boot
            $0.gaps?.removeAll { $0 == .network }
        }
        guard context.host.root == .on, await world.helper(.block)?.shield.isUp == true else {
            return note {
                $0.isBlocked = false
                $0.miss(.network)
            }
        }
    }

    /// Puts up the block that was missing, once root access is there.
    private func close() {
        Task {
            await block()
            keepWatch()
            if isSealed { tell(state) }
        }
    }

    /// Puts back what sealing off changed. Only for the owner of the Mac.
    func lift() {
        guard !isBusy, let seal = settings.seal else { return }
        isBusy = true
        context.host.finish { [self] in
            defer { isBusy = false }
            guard await world.authenticate("lift the lockdown") else {
                return tell(Headline(title: "Still sealed off.", detail: "Lifting it takes Touch ID or your password.", isAlert: true))
            }
            // Asked for in any case, which is harmless where none is up.
            let isUp = await world.helper(.unblock)?.shield.isUp ?? seal.isBlocked
            guard !isUp else {
                let hasRoot = context.host.root == .on
                return tell(Headline(title: "The network block is still up.", detail: hasRoot ? "The helper did not lift it. A restart always does." : "Lifting it takes root access.",
                                     isAlert: true, offer: hasRoot ? nil : context.host.unlock { [weak self] in self?.lift() }))
            }
            let hasWifi = seal.wifiWasOn ? await world.setWifi(true, context.host.root == .on) : true
            if seal.bluetoothWasOn { world.bluetooth.set(true) }
            settings.seal = nil
            save()
            watching?.release()
            unmute()
            tell(hasWifi ? Headline(title: "The lockdown is lifted.", detail: seal.ejected == true ? "Everything is back, except what was ejected." : "Everything is back as it was.")
                : Headline(title: "Lifted, but Wi-Fi is still off.", detail: "Switch it on in Control Center.", isAlert: true))
        }
    }

    // MARK: Staying in force

    /// As long as the Mac is sealed off, somebody looks now and then whether it really is.
    private func keepWatch() {
        watching?.release()
        guard settings.seal?.isBlocked == true else { return }
        watching = context.sample(every: 30, "Looks whether the network is still blocked", always: true) { [weak self] in Task { await self?.check() } }
    }

    /// Whether what the page says still holds. A restart takes the block down, which is the way out
    /// should all else fail. So does a program that loads firewall rules of its own; then it goes up
    /// again. And Wi-Fi may have been switched on by hand.
    private func check() async {
        guard !isBusy, let seal = settings.seal else { return }
        let report = await world.helper(.report)
        let wifi = report == nil ? await world.wifi() : report?.wifi
        guard !isBusy, settings.seal == seal else { return }
        if seal.wifiWasOn, let wifi { note { if wifi { $0.miss(.wifi) } else { $0.gaps?.removeAll { $0 == .wifi } } } }
        guard seal.isBlocked, let report, !report.shield.isUp else { return }
        let hasRestarted = seal.boot != world.boot()
        if !hasRestarted, await world.helper(.block)?.shield.isUp == true { return }
        note {
            $0.isBlocked = false
            $0.miss(.network)
        }
        watching?.release()
        if !isAway { tell(state) }
    }

    /// Whoever comes back is told what is still in force, and can undo it right there.
    private func awaitReturn() {
        returning?.release()
        let stop = world.onUnlock { [weak self] in
            guard let self else { return }
            isAway = false
            greet()
        }
        returning = context.hold("Waits until the screen is unlocked") { stop() }
    }

    private func greet() {
        returning?.release()
        returning = nil
        if isBusy { return }
        if isSealed { return tell(state) }
        followSound()
        guard let hush = settings.hush else { return }
        let things = [hush.outputs.isEmpty && hush.displays.isEmpty ? nil : "Sound", hush.inputs.isEmpty ? nil : "the microphones"].compactMap { $0 }
        let title = things.spoken.prefix(1).uppercased() + things.spoken.dropFirst()
        tell(Headline(title: "\(title) \(things == ["Sound"] ? "is" : "are") still muted.", detail: "Since you locked this Mac down.",
                      offer: Headline.Offer("Unmute") { [weak self] in self?.unmute() }, time: 15))
    }

    /// How things stand while the Mac is sealed off.
    var state: Headline {
        guard let seal = settings.seal else { return Headline(title: "This Mac is open.") }
        let lift = Headline.Offer(Self.liftTitle) { [weak self] in self?.lift() }
        let gaps = seal.gaps ?? [], stuck = seal.stuck ?? [], isOpen = !seal.isBlocked
        guard isOpen || !gaps.isEmpty || !stuck.isEmpty else {
            return Headline(title: "This Mac is sealed off.", detail: "Lifting it takes Touch ID or your password.", offer: lift, time: 15)
        }
        // With Wi-Fi off, a cable is all that is left of the network.
        let network = seal.wifiWasOn && !gaps.contains(.wifi) ? "wired networks" : "the network"
        let title = "Sealed off, except \(((isOpen ? [network] : gaps.contains(.wifi) ? ["Wi-Fi"] : []) + stuck).spoken)."
        guard isOpen else {
            return Headline(title: title, detail: stuck.isEmpty ? "It is on, and all of its traffic is blocked." : "Something still has files open there.", isAlert: true, offer: lift)
        }
        guard gaps.contains(.network) else { return Headline(title: title, detail: "Blocking every connection is switched off here.", offer: lift) }
        let close = { [weak self] in self?.close() }
        return context.host.root == .on
            ? Headline(title: title, detail: seal.boot != world.boot() ? "The restart took the network block down." : "The network block is not up.", isAlert: true, offer: Headline.Offer("Block it", run: { close() }))
            : Headline(title: title, detail: "Blocking that takes root access.", isAlert: true, offer: context.host.unlock { close() })
    }

    private func tell(_ headline: Headline) {
        context.host.announce(headline)
    }

    // MARK: Sound

    private func silence() {
        var hush = settings.hush ?? Hush()
        hush.settle(world.system)
        hush.silence(world.system)
        keep(hush)
        // A display that only sets its volume itself takes a moment to answer.
        Task {
            guard let display = await Hush.turnDownDisplay(world.system, world.display) else { return }
            var hush = settings.hush ?? Hush()
            hush.displays[display.name] = display.level
            keep(hush)
        }
    }

    /// Gives back the sound and the microphones a lockdown has silenced.
    func unmute() {
        guard let hush = settings.hush else { return }
        keep(nil)
        hush.giveBack(world.system)
        Task { [world] in await hush.turnUpDisplays(world.display) }
    }

    /// Drops what somebody has turned on again meanwhile, by whatever way.
    private func followSound() {
        guard var hush = settings.hush else { return }
        hush.settle(world.system)
        keep(hush)
    }

    /// Notes what is silent because of a lockdown, and follows the microphones for as long as one of
    /// them is.
    private func keep(_ hush: Hush?) {
        let hush = hush.flatMap { $0.isEmpty ? nil : $0 }
        if hush != settings.hush {
            settings.hush = hush
            save()
        }
        keepsMicrophonesSilent = hush?.inputs.isEmpty == false
        guard keepsMicrophonesSilent != (listening != nil) else { return }
        listening?.release()
        listening = nil
        guard keepsMicrophonesSilent else { return }
        let stop = world.system.watch(.microphones) { [weak self] in Task { @MainActor in self?.followSound() } }
        listening = context.hold("Follows the muted microphones") { stop() }
    }

    /// Notes what became of the seal, at once: whatever becomes of the app meanwhile, the way back
    /// is on record.
    private func note(_ change: (inout Seal) -> Void) {
        guard var seal = settings.seal else { return }
        change(&seal)
        settings.seal = seal
        save()
    }

    private func save() {
        guard isLive else { return }
        try? store.save(settings)
    }
}
