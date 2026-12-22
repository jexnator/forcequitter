import Foundation

/// What the window server knows about a process. Only the app can supply this; the helper runs without it.
public struct Frontend: Sendable {
    public enum Role: Sendable { case regular, accessory, background }

    public let role: Role
    public let name: String?

    public init(role: Role, name: String?) {
        self.role = role
        self.name = name
    }
}

/// A bundle or bare executable together with every process running out of it.
public struct Program: Identifiable, Equatable, Sendable {
    public enum Kind: Int, Sendable {
        /// Shows up in the Dock, like the entries of Apple's Force Quit window.
        case app
        /// Has a user interface but no Dock icon: menu bar apps and UI agents.
        case agent
        /// Third-party software without any interface: daemons, updaters, command line tools.
        case process
        /// Ships with macOS.
        case system
    }

    /// Bundle root or executable path. Stable across launches, so it doubles as the block rule key.
    public let id: String
    public let name: String
    public let kind: Kind
    public let processes: [ProcessEntry]

    public var target: Target { Target(path: id) }
    /// System software may be force quit but never unloaded or blocked: macOS restarts what it needs.
    public var isSystem: Bool { Location.isSystem(id) }
    /// Ending these would end the login session.
    public var isProtected: Bool { processes.contains { Location.isCritical($0.path) } }
    public var runsAsRoot: Bool { processes.contains { $0.uid == 0 } }
    /// It stands still because somebody told it to, as Boost does.
    public var isFrozen: Bool { processes.contains(where: \.isStopped) }
    /// The processes that run from its own files. What macOS runs on its behalf is counted with
    /// it, and says nothing about who it is.
    public var own: [ProcessEntry] { processes.filter { target.contains($0.path) } }
    /// Started and supervised by macOS; it can only be switched off in System Settings.
    public var isSystemExtension: Bool { Location.isSystemExtension(id) }

    public init(id: String, name: String, kind: Kind, processes: [ProcessEntry]) {
        self.id = id
        self.name = name
        self.kind = kind
        self.processes = processes
    }

    /// Groups a process snapshot into programs, sorted by name.
    /// - Parameters:
    ///   - frontends: Window server knowledge per pid, used to tell apps and agents from plain processes.
    ///   - own: Root of the calling app, which never lists itself.
    ///   - patron: Tells which process another one works for.
    public static func group(_ entries: [ProcessEntry], frontends: [pid_t: Frontend] = [:], excluding own: String? = nil,
                             patron: (pid_t) -> pid_t? = { _ in nil }) -> [Program] {
        let paths = Dictionary(entries.map { ($0.pid, $0.path) }) { first, _ in first }
        func root(of entry: ProcessEntry) -> String {
            let root = Location.root(of: entry.path)
            // What macOS starts to work for an app, such as the process that draws its web pages,
            // counts as part of that app: by its own name it would tell nobody anything.
            guard Location.isService(root), let app = patron(entry.pid).flatMap({ paths[$0] }).map(Location.root), app.hasSuffix(".app") else { return root }
            return app
        }
        return Dictionary(grouping: entries, by: root)
            .compactMap { root, members -> Program? in
                guard root != own else { return nil }
                // The main executable sits closest to the bundle root, so its name wins over helper names.
                let fronts = members.filter { frontends[$0.pid] != nil && $0.path.hasPrefix(root) }
                    .sorted { $0.path.utf8.count < $1.path.utf8.count }.compactMap { frontends[$0.pid] }
                let roles = fronts.map(\.role)
                let kind: Kind = roles.contains(.regular) ? .app
                    : Location.isSystem(root) ? .system
                    : roles.contains(.accessory) ? .agent : .process
                let lead = fronts.first { $0.role == .regular } ?? fronts.first
                return Program(id: root, name: lead?.name ?? Location.name(of: root), kind: kind,
                               processes: members.sorted { $0.pid < $1.pid })
            }
            // By small letters first, which is cheap and nearly the order people expect. That one is
            // not cheap, and has little left to do this way.
            .map { (key: $0.name.lowercased(), program: $0) }.sorted { $0.key < $1.key }.map(\.program)
            .sorted { lhs, rhs in
                // Finder-like ordering by name; the path settles ties so the list never reshuffles.
                switch lhs.name.localizedStandardCompare(rhs.name) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: lhs.id < rhs.id
                }
            }
    }
}
