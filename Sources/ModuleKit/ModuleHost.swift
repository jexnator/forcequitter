import AppKit
import ForcequitterKit
import Observation
import ServiceManagement

/// What macOS keeps a register of for the app: the root helper, and the start at login.
struct Enrolment: Sendable {
    var root: @Sendable () -> RootAccess.State
    var setRoot: @Sendable (Bool) -> RootAccess.State
    var atLogin: @Sendable () -> Bool
    var setAtLogin: @Sendable (Bool) throws -> Void

    static let system = Enrolment(
        root: { RootAccess.state }, setRoot: { $0 ? RootAccess.enable() : RootAccess.disable() },
        atLogin: { SMAppService.mainApp.status == .enabled },
        setAtLogin: { $0 ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() })
}

/// What the shell shares with every module: the state of the things only the app as a whole owns,
/// and a few ways to be seen.
@MainActor
@Observable
public final class ModuleHost {
    public private(set) var root: RootAccess.State
    public private(set) var launchesAtLogin: Bool
    /// Counts finished actions; the mark in the header is pressed once for each.
    public private(set) var beat = 0
    /// The shortcuts that work in every app, the shell's and the modules'.
    @ObservationIgnored public let shortcuts: ShortcutBook

    /// Set by the shell: light up the status item, bring the panel back, say something in the header.
    @ObservationIgnored public var onFlash: @MainActor () -> Void = {}
    @ObservationIgnored public var onReveal: @MainActor () -> Void = {}
    @ObservationIgnored public var onDismiss: @MainActor () -> Void = {}
    @ObservationIgnored public var onAnnounce: @MainActor (Headline) -> Void = { _ in }
    /// Brings up the list of shortcuts. Set by the shell.
    @ObservationIgnored public var onShortcuts: @MainActor () -> Void = {}
    /// Switches root access on, the way the lock in the header does. Set by the shell.
    @ObservationIgnored public var onUnlock: @MainActor () -> Void = {}
    /// Leads into another module. Set by the shell, which is the only one to know them all.
    @ObservationIgnored public var onWay: @MainActor (ModuleID, String) -> (@MainActor () -> Void)? = { _, _ in nil }

    /// Nil for a host that keeps its state to itself and never touches the machine, as previews
    /// and tests use it.
    @ObservationIgnored private let enrolment: Enrolment?
    @ObservationIgnored private var isReading = false
    /// Counts what was switched from here, to tell an answer of macOS that is older than that.
    @ObservationIgnored private var switches = 0

    @ObservationIgnored private var unfinished: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var nextWork = 0

    /// The host of the running app.
    public convenience init() {
        self.init(.system, shortcuts: ShortcutBook(directory: Files.home))
    }

    init(_ enrolment: Enrolment, shortcuts: ShortcutBook) {
        self.enrolment = enrolment
        self.shortcuts = shortcuts
        root = enrolment.root()
        launchesAtLogin = enrolment.atLogin()
    }

    /// A host that starts out as described and only changes when it is told to. It neither reads
    /// the machine nor registers anything with macOS.
    public init(root: RootAccess.State, launchesAtLogin: Bool = false, shortcuts: ShortcutBook? = nil) {
        enrolment = nil
        // Kept in memory, and nothing is taken from the Mac.
        self.shortcuts = shortcuts ?? ShortcutBook(directory: nil) { _, _ in true }
        self.root = root
        self.launchesAtLogin = launchesAtLogin
    }

    /// Reads again what can change behind the app's back, e.g. an approval in System Settings.
    /// macOS takes a frame or two to answer. It is asked in the background, because the panel
    /// opens and scrolls meanwhile.
    public func refresh() {
        guard let enrolment, !isReading else { return }
        isReading = true
        let switches = switches
        Task { [weak self] in
            let (state, atLogin) = await background { (enrolment.root(), enrolment.atLogin()) }
            guard let self else { return }
            isReading = false
            // What was switched from here meanwhile is newer than the answer.
            guard switches == self.switches else { return }
            // Assigning an equal value would still redraw everything that reads it.
            if state != root { root = state }
            if atLogin != launchesAtLogin { launchesAtLogin = atLogin }
        }
    }

    public func setRoot(_ isOn: Bool) {
        switches += 1
        root = enrolment?.setRoot(isOn) ?? (isOn ? .on : .off)
    }

    /// What a message that takes root access offers: the lock itself, right where it is missed.
    /// - Parameter work: What could not be done without. Done right away once the lock is open;
    ///   not if macOS wants the user's approval in System Settings first.
    public func unlock(then work: @escaping @MainActor () -> Void) -> Headline.Offer {
        Headline.Offer("Unlock root access") { [weak self] in
            self?.onUnlock()
            if self?.root == .on { work() }
        }
    }

    /// The way into another module, for a reading whose cause or remedy is found there. Nil while
    /// that module is switched off.
    /// - Parameter place: What to show there, in words that module understands.
    public func way(to module: ModuleID, _ place: String = "") -> (@MainActor () -> Void)? {
        onWay(module, place)
    }

    public func setLaunchesAtLogin(_ isOn: Bool) throws {
        switches += 1
        guard let enrolment else { return launchesAtLogin = isOn }
        defer { launchesAtLogin = enrolment.atLogin() }
        try enrolment.setAtLogin(isOn)
    }

    /// An action has finished: the mark answers, and on a Force Touch trackpad it is felt as well.
    public func acknowledge() {
        beat += 1
        if enrolment != nil { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
    }

    /// Something happened while nobody was looking.
    public func flash() {
        onFlash()
    }

    /// Says something for a moment: in the header, whatever module is on screen, or below the
    /// status item while the panel is closed. For results of commands that have no screen of
    /// their own to report on, and of shortcuts pressed in another app.
    public func announce(_ title: String, detail: String? = nil, isAlert: Bool = false) {
        announce(Headline(title: title, detail: detail, isAlert: isAlert))
    }

    public func announce(_ headline: Headline) {
        onAnnounce(headline)
    }

    /// Runs `work` to its end, also if the module is switched off or the app told to quit
    /// meanwhile: quitting waits for it. For what must not be left half done, such as a movie
    /// whose file is still open, or a setting of the Mac that has to be put back.
    @discardableResult
    public func finish(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = nextWork
        nextWork += 1
        let task = Task {
            await work()
            unfinished[id] = nil
        }
        unfinished[id] = task
        return task
    }

    public var isFinished: Bool { unfinished.isEmpty }

    /// Returns once nothing is left to finish, what was begun meanwhile included.
    public func finished() async {
        while let next = unfinished.values.first { await next.value }
    }

    /// Shows the list of all shortcuts, where each one can be given other keys.
    public func showShortcuts() {
        onShortcuts()
    }

    /// Puts the panel away, for work that needs the screen to itself.
    public func dismiss() {
        onDismiss()
    }

    /// Brings the panel back after a system dialog took its place.
    public func reveal() {
        onReveal()
    }
}
