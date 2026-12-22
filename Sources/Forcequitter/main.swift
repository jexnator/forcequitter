import AVFoundation
import AppKit
import Capture
import CaptureCore
import DisplaysCore
import FansCore
import RadarCore
import SoundCore
import StorageCore
import ForcequitterKit
import ModuleKit
import Processes
import ScreenCaptureKit
import Windows

/// Menu bar app: no Dock icon, no main window, just the status item and its panel.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarController?
    private var registry: Registry?
    private var signals: [DispatchSourceSignal] = []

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
        if CommandLine.arguments.contains("--check-fans") {
            exit(checkFans() ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-radar") {
            // Started through Finder or `open -n`, so that macOS counts it as the app itself.
            let report = checkRadar()
            if CommandLine.arguments.indices.contains(flag + 1) {
                try? report.write(toFile: CommandLine.arguments[flag + 1], atomically: true, encoding: .utf8)
            } else {
                print(report)
            }
            exit(EXIT_SUCCESS)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-fence") {
            let report = checkFence()
            if CommandLine.arguments.indices.contains(flag + 1) {
                try? report.write(toFile: CommandLine.arguments[flag + 1], atomically: true, encoding: .utf8)
            } else {
                print(report)
            }
            exit(EXIT_SUCCESS)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-storage") {
            let report = checkStorage()
            if CommandLine.arguments.indices.contains(flag + 1) {
                try? report.write(toFile: CommandLine.arguments[flag + 1], atomically: true, encoding: .utf8)
            } else {
                print(report)
            }
            exit(EXIT_SUCCESS)
        }
        #if DEBUG
        if let flag = CommandLine.arguments.firstIndex(of: "--check-slip") {
            let report = CapturePreview.checkSlip()
            if CommandLine.arguments.indices.contains(flag + 1) {
                try? report.write(toFile: CommandLine.arguments[flag + 1], atomically: true, encoding: .utf8)
            } else {
                print(report)
            }
            exit(EXIT_SUCCESS)
        }
        #endif
        if let flag = CommandLine.arguments.firstIndex(of: "--check-record") {
            let report = checkRecord()
            if CommandLine.arguments.indices.contains(flag + 1) {
                try? report.write(toFile: CommandLine.arguments[flag + 1], atomically: true, encoding: .utf8)
            } else {
                print(report)
            }
            exit(EXIT_SUCCESS)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-speed") {
            let report = checkSpeed()
            if CommandLine.arguments.indices.contains(flag + 1) {
                try? report.write(toFile: CommandLine.arguments[flag + 1], atomically: true, encoding: .utf8)
            } else {
                print(report)
            }
            exit(EXIT_SUCCESS)
        }
        if CommandLine.arguments.contains(WindowsCheck.holding) { WindowsCheck.holdWindow() }
        if let flag = CommandLine.arguments.firstIndex(where: { ["--check-windows", "--check-windows-move", "--check-windows-desktops"].contains($0) }) {
            let word = CommandLine.arguments[flag]
            let report = word == "--check-windows-desktops" ? WindowsCheck.desktops() : WindowsCheck.report(moves: word == "--check-windows-move")
            if CommandLine.arguments.indices.contains(flag + 1) {
                try? report.write(toFile: CommandLine.arguments[flag + 1], atomically: true, encoding: .utf8)
            } else {
                print(report)
            }
            exit(EXIT_SUCCESS)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-restart"), CommandLine.arguments.indices.contains(flag + 1) {
            let name = CommandLine.arguments.indices.contains(flag + 2) ? CommandLine.arguments[flag + 2] : nil
            try? ProcessesCheck.restart(name).write(toFile: CommandLine.arguments[flag + 1], atomically: true, encoding: .utf8)
            exit(EXIT_SUCCESS)
        }
        if CommandLine.arguments.contains("--check-sound") {
            print(checkSound())
            exit(EXIT_SUCCESS)
        }
        if CommandLine.arguments.contains("--check-displays") {
            print(checkDisplays())
            exit(EXIT_SUCCESS)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-access") {
            let report = checkAccess()
            if CommandLine.arguments.indices.contains(flag + 1) {
                try? report.write(toFile: CommandLine.arguments[flag + 1], atomically: true, encoding: .utf8)
            } else {
                print(report)
            }
            exit(EXIT_SUCCESS)
        }
        // A second copy would fight the first one over the same processes.
        let twins = NSRunningApplication.runningApplications(withBundleIdentifier: Identity.app)
        guard twins.allSatisfy({ $0 == .current }) else { return NSApp.terminate(nil) }

        let host = ModuleHost(), pulse = Pulse()
        // Creates and starts the modules that are switched on; from here on they react to events.
        let registry = Registry(manifests: Roster.modules, defaults: Roster.defaults, host: host, pulse: pulse)
        let menuBar = MenuBarController(shell: ShellModel(registry: registry, host: host, pulse: pulse))
        self.menuBar = menuBar
        self.registry = registry
        // Being told to end (logout, `kill`, an update) is answered like Quit: in order, so that
        // nothing a module holds back or keeps changed outlives the app.
        signals = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            return source
        }
        // The very first start shows where the app lives; after that it stays quiet in the menu bar.
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            // Give macOS a moment to place the new status item, so the panel knows where to hang.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { menuBar.open() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        registry?.shutDown()
    }

    /// Shuts one device of this network out of this Mac for a moment and lets it in again:
    /// `Forcequitter --check-fence`. Says what the helper did at each step and whether this Mac
    /// still reaches the device meanwhile. No addresses, only what kind of step it was.
    private func checkFence() -> String {
        guard let session = RootAccess.Session(onLoss: {}) else { return "This build has no team signature, so it cannot reach the helper." }
        defer { session.close() }
        guard let link = Link.current(), case .success(let tables) = session.send(RadarCall.neighbors) else {
            return "No network, or the helper did not answer. Root access is \(RootAccess.state)."
        }
        var lines = ["The helper reads \(tables.neighbors.count) neighbours by their old kind of address and \(tables.others.count) by the newer one."]
        // Asking for no fence where none stands changes nothing, and says how the filter stands.
        let before = (try? session.send(RadarCall.fence([])).get())?.filterRuns
        lines.append(before == true ? "Before: the filter of macOS is running already, for something else." : "Before: the filter of macOS is off.")
        let others = tables.neighbors.filter { $0.interface == link.interface && !$0.isOwn && $0.ip != link.address && $0.ip != link.gateway }
        let times = Echo.times(to: others.map(\.ip))
        // One that answers, so that it can be seen whether this Mac still reaches it.
        guard let device = others.first(where: { times[$0.ip] != nil }) ?? others.first else { return (lines + ["No other device to try it on."]).joined(separator: "\n") }
        let addresses = (tables.neighbors + tables.others).filter { $0.mac == device.mac }.map { Barred(address: $0.ip, interface: $0.interface) }
        lines.append("Trying it on a device with \(addresses.count) address\(addresses.count == 1 ? "" : "es"), which \(times[device.ip] == nil ? "keeps silent" : "answers this Mac").")
        guard case .success(let up) = session.send(RadarCall.fence(addresses)) else { return (lines + ["The helper did not answer the request."]).joined(separator: "\n") }
        lines.append(up.isFenced ? "The fence is up: the filter took the rules and is running." : "The fence did not go up (did work: \(up.didWork)).")
        if up.isFenced, times[device.ip] != nil {
            lines.append(Echo.times(to: [device.ip])[device.ip] == nil ? "This Mac no longer gets an answer from it, which it should." : "This Mac still gets an answer from it, as it should.")
        }
        if case .success(let down) = session.send(RadarCall.fence([])) {
            lines.append(down.isFenced ? "The fence did not come down." : "The fence is down again.")
            lines.append(down.filterRuns == before ? "The filter of macOS is \(before == true ? "running" : "off") again, as it was." : "The filter of macOS is not as it was before.")
        }
        if times[device.ip] != nil { lines.append(Echo.times(to: [device.ip])[device.ip] == nil ? "After that the device keeps silent." : "After that the device answers as before.") }
        return lines.joined(separator: "\n")
    }

    /// What Storage reads on this Mac, with how long each look took: `Forcequitter --check-storage`.
    /// Reads only, and like the module looks at nothing while Full Disk Access is off: macOS
    /// would ask for the data of every single app.
    private func checkStorage() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        func timed<Result>(_ work: () -> Result) -> (Result, String) {
            let start = Date(), result = work()
            return (result, String(format: "%.1f s", Date().timeIntervalSince(start)))
        }
        var lines = [Disk.volume(of: home).map { "Disk: \(Bytes.text($0.free)) free of \(Bytes.text($0.total))" } ?? "Disk: not readable"]
        guard Access.isWholeDiskOpen() else { return (lines + ["Full Disk Access is off: Storage waits for it and looks at nothing."]).joined(separator: "\n") }
        lines.append("Full Disk Access is on.")
        let clouds = SpaceScan.clouds(of: home, seenFrom: home)
        let (whole, walked) = timed { SpaceScan.look(at: home, passing: clouds) }
        if let whole {
            lines.append("Home folder: \(Bytes.text(whole.root.bytes)), \(whole.entries) files and folders in \(walked); \(whole.clouds.count) cloud folders stayed out, "
                + "\(whole.shut.count) folders stayed shut\(whole.shut.isEmpty ? "" : " (" + whole.shut.prefix(5).joined(separator: ", ") + ")"); largest: "
                + whole.root.children.prefix(5).map { "\($0.name) \(Bytes.text($0.bytes))" }.joined(separator: ", "))
        }
        let busy = Cleaner.busy(NSWorkspace.shared.runningApplications.compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? "") } })
        let (piles, surveyed) = timed { Cleaner.survey(home: home, busy: busy) }
        lines.append("What could be cleaned, added up in \(surveyed): \(Bytes.text(piles.filter { !$0.source.isShownOnly }.reduce(0) { $0 + $1.bytes }))")
        for pile in piles {
            lines.append("  \(pile.source.title): \(Bytes.text(pile.bytes)) in \(pile.items.count) \(pile.items.count == 1 ? "thing" : "things")\(pile.source.isShownOnly ? ", shown only" : ""); largest: "
                + pile.items.prefix(3).map { "\($0.url.lastPathComponent) \(Bytes.text($0.bytes))" }.joined(separator: ", "))
        }
        let (apps, listed) = timed { Leftovers.apps(in: [URL(fileURLWithPath: "/Applications"), home.appending(path: "Applications")]) }
        lines.append("Apps that can go: \(apps.count), listed in \(listed)")
        // What every app left behind, by place and name: the way to see whether the rules claim too much or too little.
        var claimed: [String: [String]] = [:]
        for app in apps {
            let found = Leftovers.find(for: app, among: apps, library: home.appending(path: "Library"))
            for leftover in found { claimed[leftover.url.path, default: []].append(app.name) }
            guard !found.isEmpty else { continue }
            lines.append("  \(app.name) left \(found.count): " + found.map { "\($0.place)/\($0.url.lastPathComponent)\($0.isSystemWide ? " (whole Mac)" : "")" }.joined(separator: ", "))
        }
        let shared = claimed.filter { $0.value.count > 1 }
        lines.append(shared.isEmpty ? "Nothing is claimed by two apps." : "Claimed by more than one app: " + shared.map { "\($0.key) by \($0.value.joined(separator: " and "))" }.joined(separator: "; "))
        for folder in [URL(fileURLWithPath: "/Applications"), home.appending(path: "Library/Caches")] {
            let (map, looked) = timed { SpaceScan.look(at: folder) }
            guard let map else { continue }
            lines.append("\(folder.path): \(Bytes.text(map.root.bytes)), \(map.entries) files and folders in \(looked), \(map.shut.count) kept shut; largest: "
                + map.root.children.prefix(4).map { "\($0.name) \(Bytes.text($0.bytes))" }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    /// Records the main display with its sound for three seconds into a file of its own, reads
    /// the movie back and removes it: `Forcequitter --check-record`.
    private func checkRecord() -> String {
        final class Result: @unchecked Sendable { var lines: [String] = [] }
        let result = Result(), done = DispatchSemaphore(value: 0)
        Task.detached {
            defer { done.signal() }
            result.lines.append("Screen recording allowed: \(CGPreflightScreenCaptureAccess() ? "yes" : "no")")
            let url = FileManager.default.temporaryDirectory.appending(path: "forcequitter-check-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: url) }
            // What ScreenCaptureKit offers to record: behind the lock screen, with the displays asleep, nothing.
            let offered = (try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true))?.displays.count
            result.lines.append("Displays macOS offers to record: \(offered.map(String.init) ?? "none, it did not answer")")
            if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true { result.lines.append("The screen is locked.") }
            let tape: any Tape
            do {
                tape = try await ScreenRecorder().start(Take(.display(CGMainDisplayID()), hasSound: true), to: url, onEnd: {})
            } catch {
                return result.lines.append("The recording did not start: \(error.localizedDescription) (\((error as NSError).domain) \((error as NSError).code))")
            }
            try? await Task.sleep(for: .seconds(3))
            guard let seconds = await tape.stop() else { return result.lines.append("Not one picture came in three seconds: there is no movie, and no file is left.") }
            let asset = AVURLAsset(url: url), bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            let video = try? await asset.loadTracks(withMediaType: .video).first, sound = try? await asset.loadTracks(withMediaType: .audio).first
            let size = (try? await video?.load(.naturalSize)) ?? .zero, length = (try? await asset.load(.duration).seconds) ?? 0
            var frames = 0
            if let video, let reader = try? AVAssetReader(asset: asset) {
                let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
                reader.add(output)
                reader.startReading()
                while output.copyNextSampleBuffer() != nil { frames += 1 }
            }
            result.lines.append("The recorder says \(String(format: "%.1f", seconds)) s. The file holds \(String(format: "%.1f", length)) s, \(Int(size.width))x\(Int(size.height)), \(frames) pictures, \(bytes / 1024) KB, \(sound == nil ? "no sound track" : "a sound track").")
        }
        done.wait()
        return result.lines.joined(separator: "\n")
    }

    /// `Forcequitter --check-speed`. Moves about a hundred megabytes.
    private func checkSpeed() -> String {
        guard SpeedTest.isAvailable else { return "This macOS has no tool to measure with." }
        let link = Link.current(), facts = link.flatMap { Wireless.facts(for: $0.interface) }
        // The router while the line is idle, then every half second while it is busy.
        let idle = link?.gateway.map { gateway in (0..<4).compactMap { _ in Echo.times(to: [gateway], rounds: 1, waiting: 0.5)[gateway].map { $0 * 1000 } } } ?? []
        final class Run: @unchecked Sendable { var result: SpeedResult?; var busy: [Double] = []; var asked = 0; var isDone = false; let lock = NSLock() }
        let run = Run(), done = DispatchSemaphore(value: 0)
        Task.detached {
            let result = await SpeedTest.Run().result(within: 8)
            run.lock.withLock { run.result = result; run.isDone = true }
            done.signal()
        }
        if let gateway = link?.gateway {
            DispatchQueue.global().async {
                while !run.lock.withLock({ run.isDone }) {
                    let answer = Echo.times(to: [gateway], rounds: 1, waiting: 0.45)[gateway]
                    run.lock.withLock {
                        run.asked += 1
                        if let answer { run.busy.append(answer * 1000) }
                    }
                    _ = poll(nil, 0, 450)
                }
            }
        }
        done.wait()
        guard var result = run.lock.withLock({ run.result }) else { return "The measurement did not finish." }
        result.link = facts
        let (busy, asked) = run.lock.withLock { (run.busy, run.asked) }
        result.router = RouterProbe(idle: Spread(idle), loaded: Spread(busy), asked: asked + 4, lost: asked + 4 - busy.count - idle.count)
        var lines = [String(format: "%.1f Mbit/s down, %.1f up, %.0f MB moved, against %@.", result.down / 1_000_000, result.up / 1_000_000, result.megabytes, result.place ?? "an unnamed server")]
        lines.append("Idle \(result.idle.map { "\(Int($0.median)) ms (\($0.count) round trips)" } ?? "not listed"), loading \(result.underDownload.map { "\(Int($0.median)) ms" } ?? "not listed"), sending \(result.underUpload.map { "\(Int($0.median)) ms" } ?? "not listed").")
        lines += Diagnosis.findings(for: result).map { "\($0.grade): \($0.title). \($0.detail)" }
        lines += SpeedVerdict.verdicts(for: result).map { "\($0.title): \($0.detail)" }
        return lines.joined(separator: "\n")
    }

    /// The sound devices and cameras of this Mac as the app reads them: `Forcequitter --check-sound`.
    /// Reads only.
    private func checkSound() -> String {
        let system = SystemSound()
        func line(_ device: SoundDevice) -> String {
            let level = device.volume.map { "at \(Int(($0 * 100).rounded())) %" } ?? "no volume of its own"
            let mute = device.isMuted.map { $0 ? ", muted" : "" } ?? ", no mute"
            return "\(device.isDefault ? "*" : " ") \(device.name) (\(device.kindTitle)): \(level)\(mute)\(device.isInUse ? ", in use" : "")"
        }
        let listeners = system.listeners().map { NSRunningApplication(processIdentifier: $0.pid)?.localizedName ?? ($0.bundle.isEmpty ? "process \($0.pid)" : $0.bundle) }
        return (["Output:"] + system.devices(.output).map(line) + ["Input:"] + system.devices(.input).map(line)
            + ["Taking sound in right now: " + (listeners.isEmpty ? "nobody" : listeners.joined(separator: ", "))]
            + ["Cameras:"] + system.cameras().map { "  \($0.name)\($0.isInUse ? ", in use" : "")" }).joined(separator: "\n")
    }

    /// The connected displays, how each one is reached and where its settings stand:
    /// `Forcequitter --check-displays`. Reads only.
    private func checkDisplays() -> String {
        // The survey answers on a queue of its own; a check has nothing else to do but wait for it.
        final class Answer: @unchecked Sendable { var monitors: [Monitor] = [] }
        let done = DispatchSemaphore(value: 0), answer = Answer()
        Task.detached {
            answer.monitors = await Monitors().survey()
            done.signal()
        }
        done.wait()
        return answer.monitors.map { monitor in
            let readings = monitor.readings.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key) \($0.value.current)/\($0.value.maximum)" }
            let place = monitor.screen.isNative ? "built in" : "external"
            return "\(monitor.name ?? "Display \(monitor.id)") (\(place)): \(monitor.reach)" + (readings.isEmpty ? "" : ", " + readings.joined(separator: ", "))
        }.joined(separator: "\n")
    }

    /// What macOS lets this app do right now, one line per permission: `Forcequitter --check-access`.
    /// Asks for nothing and changes nothing. Started through Finder or `open -n`, so that macOS
    /// answers for the app itself and not for the terminal that started it.
    private func checkAccess() -> String {
        func line(_ name: String, _ isGranted: Bool, _ use: String) -> String { "\(isGranted ? "yes" : "no ")  \(name): \(use)" }
        let root: String = switch (RootAccess.state, RootAccess.send(Hello())) {
        case (.on, .success(let helper)): "yes  Root access: the helper answers as user \(helper.user)"
        case (let state, _): "no   Root access: \(state)"
        }
        return [
            line("Accessibility", AXIsProcessTrusted(), "brightness and volume keys, moving windows"),
            line("Screen recording", CGPreflightScreenCaptureAccess(), "captures and recordings"),
            line("Input monitoring", CGPreflightListenEventAccess(), "keys pressed in other apps"),
            line("Full disk access", Access.isWholeDiskOpen(), "everything Storage looks at"),
            root,
        ].joined(separator: "\n") + "\n"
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

    /// Asks the helper to take the fans for a moment and give them straight back:
    /// `Forcequitter --check-fans`. Says whether this Mac hands them over and, if it does not, at
    /// which step and with what answer of its controller.
    private func checkFans() -> Bool {
        guard let session = RootAccess.Session(onLoss: {}) else {
            print("This build has no team signature, so it cannot reach the helper.")
            return false
        }
        defer { session.close() }
        guard case .success(let report) = session.send(FansCall.hold(.level(0.3))) else {
            print("The helper did not answer. Root access is \(RootAccess.state).")
            return false
        }
        let heat = report.hottest.map { " Hottest sensor \(Int($0.rounded()))°." } ?? ""
        switch report.state {
        case .held:
            print("This Mac hands over its fans: asked for \(report.targets.map { String(Int($0)) }.joined(separator: " and ")) rpm, and it took that.\(heat)")
            // Long enough for the helper to have looked after them a few times.
            Thread.sleep(forTimeInterval: 6)
            let later = try? session.send(FansCall.report).get()
            print(later?.state == .held ? "Still held six seconds later." : "Not held any more: \(later?.state.rawValue ?? "no answer"), \(later?.detail ?? "no detail").")
            _ = session.send(FansCall.release)
            print("Given back to macOS.")
            return later?.state == .held
        default:
            print("This Mac did not hand over its fans (\(report.state.rawValue)): \(report.detail ?? "no detail").\(heat)")
            return false
        }
    }

    /// Looks at the network once and says what macOS let through at each step:
    /// `Forcequitter --check-radar`. No addresses, only how many.
    private func checkRadar() -> String {
        guard let link = Link.current() else { return "This Mac is on no network." }
        var lines = ["Link \(link.interface), /\(link.prefix), \(link.hosts.count) other addresses, gateway \(link.gateway == nil ? "unknown" : "known")."]
        // Whether the local network is open to this app at all: a connection to the router either
        // gets an answer (open or refused) or is turned away before it leaves the Mac.
        if let gateway = link.gateway {
            let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = UInt16(80).bigEndian
            inet_pton(AF_INET, gateway, &address.sin_addr)
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            lines.append("A connection to the router: " + (result == 0 ? "answered." : "\(String(cString: strerror(errno))) (\(errno))."))
            close(socket)
        }
        Probes.knock(on: link.hosts)
        let answers = Echo.times(to: link.hosts)
        lines.append("Answered a ping across the whole network: \(answers.count).")
        lines.append("Neighbours macOS shows the app itself: \(Neighbors.table().count).")
        let told = (try? RootAccess.send(RadarCall.look).get()).map { Neighborhood(neighbors: $0.neighbors, quiet: Set($0.quiet)) }
        lines.append("Neighbours read by the root helper: \(told.map { "\($0.neighbors.count), \($0.quiet.count) of them quiet, \($0.neighbors.count { $0.isOwn }) of them this Mac" } ?? "none, it did not answer").")
        // What the devices announce, heard by the app itself: how many, and what, never who.
        let heard = Bonjour.listen()
        if heard == nil { lines.append("Bonjour: macOS says no.") }
        let offers = heard ?? [:]
        let said = Dictionary(grouping: offers.values.flatMap(\.says)) { $0 }.map { "\($0.key) \($0.value.count)" }.sorted()
        lines.append("Heard over Bonjour: \(offers.count) addresses announce something" + (said.isEmpty ? "." : " (\(said.joined(separator: ", "))).")
            + " \(offers.values.count { $0.name != nil }) with a name, \(offers.values.count { $0.model != nil }) with a model, \(offers.values.count { $0.kind != nil }) that tell what they are.")
        var world = Radar.World()
        world.helper = { told }
        let start = Date(), look = Radar.scan(world)
        lines.append(String(format: "A look took %.1f s.", Date().timeIntervalSince(start)))
        switch look {
        case .offline: lines.append("A look says: offline.")
        case .unread: lines.append("A look says: nobody answers, and there is no helper to read the list.")
        case .blocked: lines.append("A look says: blocked. macOS did not let the app look.")
        case .devices(let devices):
            lines.append("A look says: \(devices.count) devices (\(devices.map(\.kind.rawValue).joined(separator: ", "))).")
            lines.append("Of them \(devices.count { !$0.offers.isEmpty || $0.model != nil }) announce something, \(devices.count { $0.latency == nil }) keep silent, "
                + "\(devices.count { $0.kind == .hidden || $0.kind == .unknown }) stay unknown, \(devices.count { $0.mac == nil }) have no hardware address.")
            // The same without root access: what an app sees by its own means.
            world.helper = { nil }
            if case .devices(let own) = Radar.scan(world) { lines.append("Without the helper: \(own.count) devices (\(own.map(\.kind.rawValue).joined(separator: ", "))).") }
        }
        return lines.joined(separator: "\n")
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
