import AppKit
import ForcequitterCore

/// Menu bar app: no Dock icon, no main window, just the status item and its panel.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if Preview.renderIfRequested() { return NSApp.terminate(nil) }
        #endif
        if CommandLine.arguments.contains("--reset") {
            AppModel.reset()
            return NSApp.terminate(nil)
        }
        // A second copy would fight the first one over the same processes.
        let twins = NSRunningApplication.runningApplications(withBundleIdentifier: Identity.app)
        guard twins.allSatisfy({ $0 == .current }) else { return NSApp.terminate(nil) }

        let model = AppModel()
        let menuBar = MenuBarController(model: model)
        self.menuBar = menuBar
        model.start()
        // The very first start shows where the app lives; after that it stays quiet in the menu bar.
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            // Give macOS a moment to place the new status item, so the panel knows where to hang.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { menuBar.open() }
        }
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
