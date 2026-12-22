import AppKit
import ForcequitterKit
import Hardware

/// An app that plays or listens right now, or a service of macOS that does.
struct SoundApp: Identifiable, Equatable, Sendable {
    /// Its process, or that of the app it works for.
    let id: Int32
    let name: String
    /// The bundle of an app, the executable of anything else.
    let path: String
    /// The devices it does so through, by number.
    var devices: [UInt32] = []

    /// Only an app has a window that could be shown.
    var isApp: Bool { path.hasSuffix(".app") }

    /// Services of macOS that play or listen for something people know under another name.
    private static let services = ["avconferenced": "FaceTime", "corespeechd": "Siri", "systemsoundserverd": "Alert sounds"]

    /// Who is behind a process that plays or listens. Browsers and chat apps leave that to a
    /// helper: the app it works for is the one to name.
    @MainActor static func behind(_ pid: Int32) -> SoundApp? {
        for candidate in [Responsibility.patron(of: pid), pid].compactMap(\.self) {
            guard let app = NSRunningApplication(processIdentifier: candidate), let bundle = app.bundleURL, bundle.pathExtension == "app",
                  let name = app.localizedName else { continue }
            return SoundApp(id: candidate, name: name, path: bundle.path)
        }
        guard let path = Executable.path(of: pid) else { return nil }
        let executable = (path as NSString).lastPathComponent
        return SoundApp(id: pid, name: services[executable] ?? executable, path: path)
    }

    /// Brings the app to the front, the way a click in the Dock does: also out of another desktop,
    /// and with its window if it was closed.
    @MainActor static func show(_ app: SoundApp) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: NSWorkspace.OpenConfiguration())
    }
}
