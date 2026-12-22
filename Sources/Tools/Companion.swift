import AppKit
import ModuleKit
import ProcessesCore

/// What keeping awake can be tied to: an open app, or a command that runs in a terminal.
struct Companion: Identifiable, Equatable, Sendable {
    let id: pid_t
    let name: String
    /// The bundle of the app, or of the terminal the command runs in.
    let path: String
    /// Since when a command runs. Nil for an app.
    var since: Date?
    /// The terminal it runs in.
    var place: String?

    var isApp: Bool { since == nil }
    /// "Xcode quits", "npm run build is done".
    var end: String { isApp ? "\(name) quits" : "\(name) is done" }

    /// "Terminal, for 12 min": where a command runs and since when.
    func note(at now: Date) -> String {
        [place, since.map { "for \(Self.span(now.timeIntervalSince($0)))" }].compactMap { $0 }.joined(separator: ", ")
    }

    /// "less than a minute", "12 min", "2 h 5 min".
    static func span(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        guard minutes > 0 else { return "less than a minute" }
        return [minutes >= 60 ? "\(minutes / 60) h" : nil, minutes % 60 > 0 ? "\(minutes % 60) min" : nil].compactMap { $0 }.joined(separator: " ")
    }

    /// Everything that is running and comes to an end: the commands first, the latest on top, then
    /// the open apps by name.
    @MainActor static func running() -> [Companion] {
        let jobs = TerminalJob.running().map { job in
            let terminal = Patron(of: job.id).flatMap { $0.isApp ? $0 : nil }
            return Companion(id: job.id, name: job.name, path: terminal?.path ?? "", since: job.started, place: terminal?.name)
        }
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> Companion? in
            guard app.activationPolicy == .regular, app != .current, let name = app.localizedName, let path = app.bundleURL?.path else { return nil }
            return Companion(id: app.processIdentifier, name: name, path: path)
        }
        return jobs + apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
