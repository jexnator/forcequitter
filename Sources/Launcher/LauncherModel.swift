import AppKit
import LauncherCore
import ModuleKit
import Observation

/// Lives in the command palette: opens apps and files by name, and calculates.
public enum LauncherModule {
    public static let manifest = ModuleManifest(
        id: "launcher", title: "Launcher", symbol: "magnifyingglass",
        summary: "Opens apps and files, calculates (⌘K)", placement: .palette
    ) { LauncherModel(context: $0) }
}

@MainActor
@Observable
public final class LauncherModel: ForcequitterModule {
    /// Where the answers come from and where they go. Replaced in previews and tests.
    struct World {
        var apps: @MainActor () -> [Hit] = { Applications.installed() }
        var search: @MainActor (@escaping @MainActor ([Hit]) -> Void) -> any FileSearching = { Spotlight(onHits: $0) }
        var open: @MainActor (Hit) -> Void = { NSWorkspace.shared.open(URL(fileURLWithPath: $0.path)) }
        var copy: @MainActor (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    /// What the search has found for the text that was looked for last.
    private(set) var found: [Hit] = []

    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let world: World
    @ObservationIgnored private lazy var search = world.search { [weak self] hits in self?.found = hits }
    /// Read once while the palette is up; apps come and go between two visits.
    @ObservationIgnored private var apps: [Hit]?
    @ObservationIgnored private var sought: String?
    @ObservationIgnored private var pause: Hold?

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World())
    }

    init(context: ModuleContext, world: World) {
        self.context = context
        self.world = world
    }

    public func start() {}

    public func stop() {
        seek(nil)
    }

    public func seek(_ query: String?) {
        let query = query?.trimmingCharacters(in: .whitespaces)
        guard query != sought else { return }
        sought = query
        pause?.release()
        guard let query, query.count >= 2 else {
            // Too little to go on, or the palette is gone: nothing is looked for, nothing is kept.
            search.stop()
            if !found.isEmpty { found = [] }
            if query == nil { apps = nil }
            return
        }
        if apps == nil { apps = world.apps() }
        // A pause in typing sets off a search, not every single letter.
        pause = context.after(0.15) { [weak self] in self?.search.start(query) }
    }

    public var prompt: String { "App, file, sum or command" }
    public var example: String? { "1250 + 7.7%" }

    public func commands(matching query: String) -> [Command] {
        var commands: [Command] = []
        if let value = Calculator.evaluate(query) {
            let plain = Calculator.format(value, isGrouped: false)
            commands.append(Command(id: "launcher.result", title: "= " + Calculator.format(value, isGrouped: true), detail: "Copies the result",
                                    icon: .symbol("equal"), isAnswer: true) { [weak self] in
                self?.world.copy(plain)
                self?.context.host.announce("Copied \(plain).")
            })
        }
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard needle.count >= 2 else { return commands }
        // The best few of each, picked by how well they match and not by the alphabet.
        func best(_ hits: [Hit]) -> ArraySlice<Command> {
            Command.ranked(hits.map { hit in
                Command(id: "launcher.open.\(hit.path)", title: hit.name, detail: Self.detail(of: hit), icon: .file(hit.path)) { [weak self] in self?.world.open(hit) }
            }, for: needle).prefix(6)
        }
        let installed = apps ?? [], known = Set(installed.map(\.path))
        // What the search found belongs to the text it was started with; the letters typed since narrow it down.
        return commands + best(installed) + best(found.filter { !known.contains($0.path) })
    }

    /// What Return does with a hit, and for files where it lies.
    private static func detail(of hit: Hit) -> String {
        let folder = ((hit.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
        switch hit.kind {
        case .app: return "Opens the app"
        case .folder: return "Opens the folder in \(folder)"
        case .file: return "Opens the file in \(folder)"
        }
    }
}
