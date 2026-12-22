import AppKit
import ForcequitterKit
import Hardware

/// Whom a process works for, as a user would name it: the app with its icon, and not the helper it
/// started for the work.
public struct Patron: Identifiable, Equatable, Sendable {
    /// The process of the app, or the one asked about if no app stands behind it.
    public let id: pid_t
    public let name: String
    /// The bundle of an app, the executable of anything else.
    public let path: String

    /// Only an app has a window that could be shown, and can be asked to quit.
    public var isApp: Bool { path.hasSuffix(".app") }

    public init(id: pid_t, name: String, path: String) {
        self.id = id
        self.name = name
        self.path = path
    }

    /// Nil if the process is gone, or keeps to itself what it runs.
    @MainActor public init?(of pid: pid_t) {
        for candidate in [Responsibility.patron(of: pid), pid].compactMap(\.self) {
            guard let app = NSRunningApplication(processIdentifier: candidate), let bundle = app.bundleURL, bundle.pathExtension == "app",
                  let name = app.localizedName else { continue }
            self.init(id: candidate, name: name, path: bundle.path)
            return
        }
        guard let path = Executable.path(of: pid) else { return nil }
        self.init(id: pid, name: (path as NSString).lastPathComponent, path: path)
    }
}
