import ForcequitterKit
import Foundation
import Observation

/// Knows every module, creates the ones that are switched on and decides which of them is being
/// watched. A module that is off is nothing but its manifest.
@MainActor
@Observable
public final class Registry {
    private struct Live {
        let module: any ForcequitterModule
        let context: ModuleContext
    }

    public let manifests: [ModuleManifest]
    /// Modules that are switched on and running.
    public private(set) var enabled: Set<ModuleID> = []
    /// The module the panel shows.
    public private(set) var active: ModuleID?

    @ObservationIgnored private var live: [ModuleID: Live] = [:]
    /// What the user switched on. A module in here that cannot run right now (its hardware is not
    /// connected, say) comes back by itself once it can.
    @ObservationIgnored private var wanted: Set<ModuleID>
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var isCovered = false
    /// Modules that were told they are on screen.
    @ObservationIgnored private var attended: Set<ModuleID> = []
    private let host: ModuleHost
    private let pulse: Pulse
    private let directory: URL
    private let store: Store<[String]>

    /// - Parameters:
    ///   - defaults: What is on before the user has chosen anything.
    ///   - directory: Where the choice and the modules' own files are kept.
    public init(manifests: [ModuleManifest], defaults: [ModuleID] = [], host: ModuleHost, pulse: Pulse, directory: URL = Files.home) {
        self.manifests = manifests
        self.host = host
        self.pulse = pulse
        self.directory = directory
        store = Store(file: directory.appending(path: "modules.json"))
        wanted = Set(store.load()?.map(ModuleID.init(rawValue:)) ?? defaults)
        for manifest in manifests where wanted.contains(manifest.id) { switchOn(manifest) }
        active = dock.first?.id
    }

    /// The switched-on modules that have a screen of their own, in their fixed order.
    public var dock: [ModuleManifest] { running.filter { $0.placement == .dock } }

    /// Everything that is switched on, including what lives in the palette only.
    private var running: [ModuleManifest] { manifests.filter { enabled.contains($0.id) } }

    public var current: (any ForcequitterModule)? { active.flatMap { live[$0]?.module } }

    public func module(_ id: ModuleID) -> (any ForcequitterModule)? {
        enabled.contains(id) ? live[id]?.module : nil
    }

    public func availability(of id: ModuleID) -> Availability {
        manifests.first { $0.id == id }?.probe() ?? .unavailable("Unknown module.")
    }

    /// What a module holds right now, in words. Empty means it costs nothing at this moment.
    public func holdings(of id: ModuleID) -> [String] {
        live[id]?.context.notes ?? []
    }

    public func setEnabled(_ id: ModuleID, _ isOn: Bool) {
        guard let manifest = manifests.first(where: { $0.id == id }), enabled.contains(id) != isOn else { return }
        if isOn {
            wanted.insert(id)
            if switchOn(manifest), active == nil { active = dock.first?.id }
        } else {
            wanted.remove(id)
            switchOff(id)
            if active == id { active = dock.first?.id }
        }
        retarget()
        // Not being able to remember the choice is no reason to refuse it.
        try? store.save(manifests.map(\.id).filter(wanted.contains).map(\.rawValue))
    }

    /// Brings a switched-on module on screen.
    public func show(_ id: ModuleID) {
        guard dock.contains(where: { $0.id == id }), active != id else { return }
        active = id
        retarget()
    }

    /// The panel opened or closed, or something came to lie over the module it shows.
    public func panel(isOpen: Bool, isCovered: Bool = false) {
        self.isOpen = isOpen
        self.isCovered = isCovered
        retarget()
    }

    /// Everything the modules are changing on the system right now.
    public var states: [ActiveState] {
        running.flatMap { live[$0.id]?.module.states ?? [] }
    }

    /// What of it is going on, and so worth a sign: a chip, a dot on the rail and one in the menu bar.
    public var ongoing: [ActiveState] { states.filter { !$0.isLasting } }

    /// Whether something is going on in a module.
    public func isBusy(_ id: ModuleID) -> Bool {
        live[id]?.module.states.contains { !$0.isLasting } == true
    }

    /// What the modules want shown in the menu bar.
    public var indicators: [Indicator] {
        running.flatMap { live[$0.id]?.module.indicators ?? [] }
    }

    /// The kill switch for Forcequitter itself: ends every running intervention.
    public func revertAll() {
        states.forEach { $0.end() }
    }

    /// The app is about to end: every module hands back to macOS what it took over. Which modules
    /// are switched on is not touched, so the next launch finds them as they were.
    public func shutDown() {
        Array(live.keys).forEach(switchOff)
    }

    /// The switched-on modules as the palette asks them: those that live in it come first.
    private var palette: [(manifest: ModuleManifest, module: any ForcequitterModule)] {
        (running.filter { $0.placement == .palette } + dock).compactMap { manifest in live[manifest.id].map { (manifest, $0.module) } }
    }

    /// What the switched-on modules offer to the palette, each with the module it comes from.
    public func commands(matching query: String) -> [(manifest: ModuleManifest, command: Command)] {
        palette.flatMap { entry in entry.module.commands(matching: query).map { (entry.manifest, $0) } }
    }

    /// Placeholder of the palette: what a module that lives in it can be asked for.
    public var palettePrompt: String? { palette.first { $0.manifest.placement == .palette }?.module.prompt }

    /// What can be typed into the palette, one example per module that has one.
    public var examples: [String] { palette.compactMap(\.module.example) }

    /// Tells every module what is being looked for in the palette, or that the palette closed.
    public func seek(_ query: String?) {
        live.values.forEach { $0.module.seek(query) }
    }

    @discardableResult
    private func switchOn(_ manifest: ModuleManifest) -> Bool {
        if case .unavailable = manifest.probe() { return false }
        let context = ModuleContext(host: host, directory: directory, pulse: pulse, name: manifest.title)
        let module = manifest.make(context)
        live[manifest.id] = Live(module: module, context: context)
        enabled.insert(manifest.id)
        module.start()
        return true
    }

    private func switchOff(_ id: ModuleID) {
        guard let entry = live.removeValue(forKey: id) else { return }
        enabled.remove(id)
        entry.context.watch(false)
        if attended.remove(id) != nil { entry.module.attention(false) }
        entry.module.stop()
        // Whatever the module did not give back itself is taken from it here.
        entry.context.revoke()
    }

    /// Only the module the open panel shows is on screen, and its clocks only run while it can
    /// actually be seen: not while the list of modules or the palette lies over it.
    private func retarget() {
        for (id, entry) in live {
            let isOnScreen = isOpen && id == active
            entry.context.watch(isOnScreen && !isCovered)
            guard isOnScreen != attended.contains(id) else { continue }
            if isOnScreen { attended.insert(id) } else { attended.remove(id) }
            entry.module.attention(isOnScreen)
        }
    }
}
