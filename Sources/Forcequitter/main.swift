import AppKit
import ForcequitterKit
import ModuleKit
import Windows

/// Menu bar app: no Dock icon, no main window, just the status item and its panel.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarController?
    private var registry: Registry?
    private var host: ModuleHost?
    private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if Preview.renderIfRequested() { return NSApp.terminate(nil) }
        #endif
        if CommandLine.arguments.contains("--reset") {
            ShellModel.reset(Roster.modules)
            return NSApp.terminate(nil)
        }
        if CommandLine.arguments.contains(WindowsCheck.holding) { WindowsCheck.holdWindow() }
        if Checks.run(CommandLine.arguments) { exit(EXIT_SUCCESS) }
        // A second copy would fight the first one over the same processes.
        let twins = NSRunningApplication.runningApplications(withBundleIdentifier: Identity.app)
        guard twins.allSatisfy({ $0 == .current }) else { return NSApp.terminate(nil) }

        let host = ModuleHost(), pulse = Pulse()
        // Creates and starts the modules that are switched on; from here on they react to events.
        let registry = Registry(manifests: Roster.modules, defaults: Roster.defaults, host: host, pulse: pulse)
        let shell = ShellModel(registry: registry, host: host, pulse: pulse), menuBar = MenuBarController(shell: shell)
        self.menuBar = menuBar
        self.registry = registry
        self.host = host
        // Being told to end (logout, `kill`, an update) is answered like Quit: in order, so that
        // nothing a module holds back or keeps changed outlives the app.
        signals = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApplication.quit() }
            source.resume()
            return source
        }
        // The very first start shows where the app lives and what it can do; after that it stays
        // quiet in the menu bar.
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            // Give macOS a moment to place the new status item, so the panel knows where to hang.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                menuBar.open()
                shell.welcome()
            }
        }
    }

    /// Every module hands back to macOS what it took over, and what must not be left half done is
    /// finished first: a recording gets its end, the energy mode its old value.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        registry?.shutDown()
        guard let host, !host.isFinished else { return .terminateNow }
        // A disk or a helper that hangs must not keep the user from logging out.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { _exit(EXIT_SUCCESS) }
        Task {
            await host.finished()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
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

extension NSApplication {
    /// Ends the app in order. By way of the run loop, never from within a block of the main queue:
    /// what is finished before the end runs on that queue, and would wait for the block to return.
    static func quit() {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }
}

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
