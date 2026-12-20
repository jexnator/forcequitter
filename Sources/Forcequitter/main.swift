import AppKit
import ForcequitterKit
import ModuleKit

/// Menu bar app: no Dock icon, no main window, just the status item and its panel.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if Preview.renderIfRequested() { return NSApp.terminate(nil) }
        #endif
        if CommandLine.arguments.contains("--reset") {
            ShellModel.reset(Roster.modules)
            return NSApp.terminate(nil)
        }
        if CommandLine.arguments.contains("--check-helper") {
            exit(checkHelper() ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        // A second copy would fight the first one over the same processes.
        let twins = NSRunningApplication.runningApplications(withBundleIdentifier: Identity.app)
        guard twins.allSatisfy({ $0 == .current }) else { return NSApp.terminate(nil) }

        let host = ModuleHost(), pulse = Pulse()
        // Creates and starts the modules that are switched on; from here on they react to events.
        let registry = Registry(manifests: Roster.modules, defaults: Roster.defaults, host: host, pulse: pulse)
        let menuBar = MenuBarController(shell: ShellModel(registry: registry, host: host, pulse: pulse))
        self.menuBar = menuBar
        // The very first start shows where the app lives; after that it stays quiet in the menu bar.
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            // Give macOS a moment to place the new status item, so the panel knows where to hang.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { menuBar.open() }
        }
    }

    /// One round trip through the real helper that changes nothing: `Forcequitter --check-helper`.
    /// Says in a line whether root access works, and if not, at which end it fails.
    private func checkHelper() -> Bool {
        switch (RootAccess.state, RootAccess.send(Hello())) {
        case (.unavailable, _):
            print("This build has no team signature, so it cannot have root access.")
        case (let state, .failure(let failure)):
            print("Root access is \(state), and the helper did not answer: \(failure.rawValue).")
        case (let state, .success(let helper)):
            print("Root access is \(state). The helper answers as user \(helper.user), speaks version \(helper.version) and serves: "
                + helper.namespaces.joined(separator: ", ") + ".")
            return helper.user == 0
        }
        return false
    }

    /// `forcequitter://` links, for scripts and shortcuts.
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.compactMap(ShellModel.Link.init).forEach { menuBar?.follow($0) }
    }

    /// Opening the app again (Finder, Spotlight, `open -a`) brings up the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        menuBar?.open()
        return false
    }
}

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
