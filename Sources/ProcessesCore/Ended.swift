import Darwin
import ForcequitterKit
import Foundation

/// The start of this Mac that everything since belongs to. launchd loads every job anew at a
/// start, so whatever was unloaded before it needs no loading again.
public enum Boot {
    /// The kernel draws it anew at every start. The time of the start would not do: it moves
    /// whenever the clock is set.
    public static var session: String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var text = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &text, &size, nil, 0) == 0 else { return "" }
        return String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}

/// A program Forcequitter ended, with the launchd jobs it unloaded on the way: what it takes
/// to start it again as it was.
public struct Ended: Codable, Identifiable, Equatable, Sendable {
    public var id: String { target.path }
    public let target: Target
    public var name: String
    /// It is a bundle with an interface, which is opened once its services are loaded.
    public var isApp: Bool
    public var at: Date
    /// The start of the Mac it was ended in.
    public let boot: String
    /// How many processes went.
    public var processes: Int
    /// Jobs of the user's session and of the whole Mac that were unloaded.
    public var jobs: [Unloaded]

    public init(target: Target, name: String, isApp: Bool, at: Date = Date(), boot: String = Boot.session, processes: Int, jobs: [Unloaded]) {
        self.target = target
        self.name = name
        self.isApp = isApp
        self.at = at
        self.boot = boot
        self.processes = processes
        self.jobs = jobs
    }

    /// The jobs in the order they are loaded again: those of the whole Mac first, then the
    /// services of the user's session, and last what brings up the interface of the app itself.
    public var order: [Unloaded] {
        func rank(_ job: Unloaded) -> Int {
            if job.service.domain == Launchd.systemDomain { return 0 }
            // The interface is what runs out of the bundle's own folder for programs.
            guard let program = job.program, program.hasPrefix(target.path + "/Contents/MacOS/") else { return 1 }
            return 2
        }
        return jobs.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// Takes in what a later ending of the same program unloaded: what went before stays noted.
    public mutating func merge(_ other: Ended) {
        name = other.name
        isApp = isApp || other.isApp
        at = other.at
        processes = max(processes, other.processes)
        jobs += other.jobs.filter { job in !jobs.contains { $0.service == job.service } }
    }
}

/// The programs that were ended since the Mac started and are not back yet.
public struct Endings: Sendable {
    private let store: Store<[Ended]>
    private let boot: String

    /// - Parameters:
    ///   - file: Where the list is kept.
    ///   - boot: The start of the Mac that counts as now.
    public init(file: URL, boot: String = Boot.session) {
        store = Store(file: file)
        self.boot = boot
    }

    /// What was ended since this start of the Mac. Notes from before it are void: launchd has
    /// loaded every job again since.
    public func load() -> [Ended] {
        (store.load() ?? []).filter { $0.boot == boot }
    }

    public func save(_ ended: [Ended]) throws {
        try store.save(ended)
    }
}

/// What the root helper unloaded since the Mac started, by label. It lies where only root
/// writes and where macOS clears out at every start, so that the helper loads nothing again
/// but what it took down itself.
public struct Unloadings: Sendable {
    private let file: URL

    public init(file: URL = URL(fileURLWithPath: "/var/run").appending(path: Identity.helper + ".unloaded")) {
        self.file = file
    }

    public func load() -> [Unloaded] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Unloaded].self, from: data)) ?? []
    }

    /// Adds jobs, each once: a later note of the same job takes the place of the earlier one.
    public func add(_ jobs: [Unloaded]) {
        guard !jobs.isEmpty else { return }
        save(load().filter { old in !jobs.contains { $0.service == old.service } } + jobs)
    }

    public func remove(_ services: [LaunchdService]) {
        guard !services.isEmpty else { return }
        save(load().filter { !services.contains($0.service) })
    }

    private func save(_ jobs: [Unloaded]) {
        guard let data = try? JSONEncoder().encode(jobs) else { return }
        // Written whole or not at all, and for nobody but its owner to change.
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    }
}
