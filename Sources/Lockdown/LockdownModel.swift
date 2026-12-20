import AppKit
import ForcequitterKit
import Hardware
import LocalAuthentication
import LockdownCore
import ModuleKit
import Observation
import ToolsCore

/// An app that can be put on the list of what a lockdown quits.
struct LockApp: Identifiable, Equatable, Sendable {
    /// Bundle identifier.
    let id: String
    let name: String
    let path: String
}

/// What a hard lockdown changed, so that lifting it puts exactly that back.
struct Seal: Codable, Equatable, Sendable {
    var isBlocked = false
    var wifiWasOn = false
    var bluetoothWasOn = false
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
    /// Present while a hard lockdown is in force. It outlives the app on purpose.
    var seal: Seal?
}

/// State and behaviour behind Lockdown: one move for the moment the Mac has to be shut tight.
@MainActor
@Observable
public final class LockdownModel {
    /// One of the things a lockdown does, as a switch.
    enum Step: String, CaseIterable, Sendable {
        case locksScreen, mutes, clearsClipboard, blocksNetwork, switchesWifiOff, switchesBluetoothOff, ejects

        var isHard: Bool { [.blocksNetwork, .switchesWifiOff, .switchesBluetoothOff, .ejects].contains(self) }
    }

    /// Everything a lockdown touches outside of the app. Replaced in previews and tests.
    struct World {
        var lockScreen: @MainActor () -> Void = {
            // Where the direct call is gone, the display is put to sleep, which locks wherever a
            // password is asked for right away.
            if !ScreenLock.lock() { _ = Tool.run("/usr/bin/pmset", ["displaysleepnow"]) }
        }
        var mute: @MainActor () -> Void = {
            Sound.setMuted(true, .output)
            Sound.setMuted(true, .input)
        }
        var clearClipboard: @MainActor () -> Void = { NSPasteboard.general.clearContents() }
        var apps: @MainActor () -> [LockApp] = {
            NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.activationPolicy == .regular, app != .current, let id = app.bundleIdentifier, let path = app.bundleURL?.path else { return nil }
                return LockApp(id: id, name: app.localizedName ?? id, path: path)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        /// Asks apps to quit. Returns the ones that are still there, to be ended by force.
        var quit: @MainActor (_ ids: [String], _ byForce: Bool) -> Void = { ids, byForce in
            for app in NSWorkspace.shared.runningApplications where ids.contains(app.bundleIdentifier ?? "") {
                _ = byForce ? app.forceTerminate() : app.terminate()
            }
        }
        var eject: @MainActor () -> Void = {
            for volume in Volume.removable() {
                FileManager.default.unmountVolume(at: volume.url, options: [.allPartitionsAndEjectDisk, .withoutUI]) { _ in }
            }
        }
        var bluetooth: (isAvailable: Bool, isOn: @MainActor () -> Bool?, set: @MainActor (Bool) -> Void)
            = (Bluetooth.isAvailable, { Bluetooth.isOn }, { Bluetooth.setPower($0) })
        var helper: @Sendable (LockdownCall) async -> LockdownCall.Reply? = { await HelperLine.ask($0) }
        /// The owner of the Mac proves it is them: Touch ID, Apple Watch or the password.
        var authenticate: @MainActor (_ reason: String) async -> Bool = { reason in
            await withCheckedContinuation { continuation in
                LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { isOwner, _ in continuation.resume(returning: isOwner) }
            }
        }
    }

    private(set) var settings = LockdownSettings()
    private(set) var apps: [LockApp] = []
    private(set) var isBusy = false
    /// The result of the last action, shown until the next one.
    private(set) var notice: Headline?

    @ObservationIgnored let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let store: Store<LockdownSettings>
    @ObservationIgnored private let isLive: Bool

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

    public func start() {}

    public func attention(_ isOnScreen: Bool) {
        if isOnScreen { apps = world.apps() }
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
        case .switchesBluetoothOff: settings.switchesBluetoothOff && world.bluetooth.isAvailable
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
        case .switchesBluetoothOff: settings.switchesBluetoothOff = isOn
        case .ejects: settings.ejects = isOn
        }
        save()
    }

    func quits(_ app: LockApp) -> Bool {
        settings.quits.contains(app.id)
    }

    func setQuits(_ app: LockApp, _ isOn: Bool) {
        settings.quits.removeAll { $0 == app.id }
        if isOn { settings.quits.append(app.id) }
        save()
    }

    // MARK: Lockdown

    /// The soft lockdown: what can be done at once and undone by unlocking the screen.
    func lock() {
        if settings.clearsClipboard { world.clearClipboard() }
        if settings.mutes { world.mute() }
        if !settings.quits.isEmpty {
            let ids = settings.quits
            world.quit(ids, false)
            // Whatever is still there after a moment, e.g. behind a "Save changes?" sheet, goes.
            context.after(2) { [world] in world.quit(ids, true) }
        }
        context.host.dismiss()
        // Last, so that everything before it happens behind a locked screen at the latest.
        if settings.locksScreen { world.lockScreen() }
    }

    /// The hard lockdown: cuts the Mac off as well. Stays in force until `lift`.
    func seal() {
        guard !isBusy, !isSealed else { return }
        isBusy = true
        notice = nil
        Task {
            var seal = Seal(), missed: [String] = []
            let hasRoot = context.host.root == .on
            if settings.blocksNetwork {
                seal.isBlocked = hasRoot ? await world.helper(.block)?.shield.isUp == true : false
                if !seal.isBlocked { missed.append("the network block") }
            }
            if settings.switchesWifiOff {
                seal.wifiWasOn = hasRoot ? await world.helper(.report)?.wifi == true : false
                if seal.wifiWasOn, await world.helper(.wifi(false))?.wifi != false { missed.append("Wi-Fi") }
                if !hasRoot { missed.append("Wi-Fi") }
            }
            if does(.switchesBluetoothOff) {
                seal.bluetoothWasOn = world.bluetooth.isOn() == true
                if seal.bluetoothWasOn { world.bluetooth.set(false) }
            }
            if settings.ejects { world.eject() }
            settings.seal = seal
            save()
            isBusy = false
            // Half a lockdown is still a lockdown, but it has to say what is missing.
            if !missed.isEmpty {
                notice = Headline(title: "Sealed off, except \(missed.joined(separator: " and ")).",
                                  detail: hasRoot ? "The helper did not confirm it." : "That takes root access, which is off.", isAlert: true)
            }
            lock()
        }
    }

    /// Lifts the hard lockdown and puts back what it changed. Only for the owner of the Mac.
    func lift() {
        guard !isBusy, let seal = settings.seal else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            guard await world.authenticate("lift the lockdown") else {
                return notice = Headline(title: "Still sealed off.", detail: "Lifting it takes Touch ID or your password.", isAlert: true)
            }
            if seal.isBlocked, await world.helper(.unblock)?.shield.isUp != false {
                return notice = Headline(title: "The network block is still up.", detail: "The helper did not lift it. A restart always does.", isAlert: true)
            }
            if seal.wifiWasOn { _ = await world.helper(.wifi(true)) }
            if seal.bluetoothWasOn { world.bluetooth.set(true) }
            settings.seal = nil
            save()
            notice = Headline(title: "The lockdown is lifted.", detail: "The network is back as it was.")
        }
    }

    private func save() {
        guard isLive else { return }
        try? store.save(settings)
    }
}
