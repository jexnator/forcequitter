import AVFoundation
import AppKit
import Battery
import Boost
import Capture
import CaptureCore
import DisplaysCore
import FansCore
import ForcequitterKit
import Hardware
import Lockdown
import ModuleKit
import Processes
import RadarCore
import ScreenCaptureKit
import Sound
import StorageCore
import Telemetry
import Tools
import Windows
import os

/// What works on this very Mac, and what does not: each check runs with a flag instead of the
/// panel, says what it found and ends.
///
///     Forcequitter --check-access               prints it
///     Forcequitter --check-access <file>        writes it into a file
///
/// Started through Finder or `open -n`, macOS answers for the app itself and not for the
/// terminal it was started from. That is what the file is for.
@MainActor
enum Checks {
    /// By flag. What follows the file on the command line is handed to the check.
    private static var all: [String: @MainActor (_ detail: String?) -> String] {
        var all: [String: @MainActor (String?) -> String] = [
            "--check-access": { _ in access() },
            "--check-battery": { _ in BatteryCheck.report() },
            "--check-boost": { _ in BoostCheck.report() },
            "--check-displays": { _ in displays() },
            "--check-fans": { _ in fans() },
            "--check-fence": { fence(on: $0) },
            "--check-helper": { _ in helper() },
            "--check-lockdown": { _ in LockdownCheck.report() },
            "--check-processes": { _ in ProcessesCheck.load() },
            "--check-radar": { _ in radar() },
            "--check-record": { _ in record() },
            "--check-restart": { ProcessesCheck.restart($0) },
            "--check-sound": { _ in SoundCheck.report() },
            "--check-speed": { _ in speed() },
            "--check-storage": { _ in storage() },
            "--check-telemetry": { _ in TelemetryCheck.report() },
            "--check-tools": { _ in ToolsCheck.report() },
            "--check-windows": { _ in WindowsCheck.report(moves: false) },
            "--check-windows-move": { _ in WindowsCheck.report(moves: true) },
            "--check-windows-desktops": { _ in WindowsCheck.desktops() },
        ]
        #if DEBUG
        all["--check-slip"] = { _ in CapturePreview.checkSlip() }
        #endif
        return all
    }

    /// Carries out the check the app was started with. False if it was started without one.
    static func run(_ arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(where: { all[$0] != nil }), let check = all[arguments[index]] else { return false }
        let rest = arguments.dropFirst(index + 1)
        let report = check(rest.dropFirst().first)
        guard let file = rest.first else {
            print(report)
            return true
        }
        do {
            try (report + "\n").write(toFile: file, atomically: true, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n\(report)\n".utf8))
        }
        return true
    }

    /// Shuts one device of this network out of this Mac for a moment and lets it in again:
    /// `Forcequitter --check-fence`. Says what the helper did at each step and whether this Mac
    /// still reaches the device meanwhile. No addresses, only what kind of step it was.
    ///
    /// - Parameter address: Tried instead of a device. One that nobody has, such as 192.0.2.1,
    ///   shows how the filter takes the rules without anybody being shut out.
    private static func fence(on address: String?) -> String {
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
        let times = Echo.times(to: address.map { [$0] } ?? others.map(\.ip))
        // One that answers, so that it can be seen whether this Mac still reaches it.
        let device = others.first { times[$0.ip] != nil } ?? others.first
        guard let target = address ?? device?.ip else { return (lines + ["No other device to try it on."]).joined(separator: "\n") }
        let addresses = address.map { [Barred(address: $0, interface: link.interface)] }
            ?? (tables.neighbors + tables.others).filter { $0.mac == device?.mac }.map { Barred(address: $0.ip, interface: $0.interface) }
        lines.append("Trying it on \(address == nil ? "a device" : "somebody") with \(addresses.count) address\(addresses.count == 1 ? "" : "es"), who \(times[target] == nil ? "keeps silent" : "answers this Mac").")
        guard case .success(let up) = session.send(RadarCall.fence(addresses)) else { return (lines + ["The helper did not answer the request."]).joined(separator: "\n") }
        lines.append(up.isFenced ? "The fence is up: the filter took the rules, asks them and is running." : "The fence did not go up (did work: \(up.didWork)).")
        if up.isFenced, times[target] != nil {
            lines.append(Echo.times(to: [target])[target] == nil ? "This Mac no longer gets an answer from it, which it should." : "This Mac still gets an answer from it, as it should.")
        }
        if case .success(let down) = session.send(RadarCall.fence([])) {
            lines.append(down.isFenced ? "The fence did not come down." : "The fence is down again.")
            lines.append(down.filterRuns == before ? "The filter of macOS is \(before == true ? "running" : "off") again, as it was." : "The filter of macOS is not as it was before.")
        }
        if times[target] != nil { lines.append(Echo.times(to: [target])[target] == nil ? "After that the device keeps silent." : "After that the device answers as before.") }
        return lines.joined(separator: "\n")
    }

    /// What a scan of Storage finds on this Mac and when it finds it: `Forcequitter --check-storage`.
    /// Reads only, and like the module looks at nothing while Full Disk Access is off: macOS
    /// would ask for the data of every single app.
    private static func storage() -> String {
        let home = Disk.real(FileManager.default.homeDirectoryForCurrentUser), appFolders = [URL(fileURLWithPath: "/Applications"), home.appending(path: "Applications")]
        let start = Date(), now = Int(start.timeIntervalSince1970)
        var lines = [Disk.volume(of: home).map { "Disk: \(Bytes.text($0.free)) free of \(Bytes.text($0.total))" } ?? "Disk: not readable"]
        guard Access.isWholeDiskOpen() else { return (lines + ["Full Disk Access is off: Storage waits for it and looks at nothing."]).joined(separator: "\n") }
        lines.append("Full Disk Access is on.")
        let running = Running(NSWorkspace.shared.runningApplications.compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? "") } })
        let subject = Scan.Subject(home: home, appFolders: appFolders, system: URL(fileURLWithPath: "/Library"), running: running, countsClouds: false) {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
        let heard = OSAllocatedUnfairLock(initialState: [String]()), found = OSAllocatedUnfairLock(initialState: [Shelf: [Pile]]())
        Scan.run(subject, now: now, isCancelled: { false }) { news in
            let after = String(format: "%5.1f s", Date().timeIntervalSince(start))
            switch news {
            case .progress: break
            case .found(let shelf, let piles):
                found.withLock { $0[shelf] = piles }
                heard.withLock { $0.append("\(after)  \(shelf.title): \(Bytes.text(piles.filter { $0.kind.fate != .kept }.reduce(0) { $0 + $1.bytes }))") }
            case .mapped(let map):
                heard.withLock {
                    $0.append("\(after)  Map of the home folder: \(Bytes.text(map.root.bytes)), \(map.entries) files and folders; \(map.clouds.count) cloud folders stayed out, \(map.shut.count) folders stayed shut; largest: "
                        + map.root.children.prefix(5).map { "\($0.name) \(Bytes.text($0.bytes))" }.joined(separator: ", "))
                }
            }
        }
        lines.append(String(format: "One scan, done after %.1f s:", Date().timeIntervalSince(start)))
        lines += heard.withLock { $0 }
        let finds = found.withLock { $0 }
        // Every single thing with what becomes of it: the way to see whether the rules offer too much.
        for pile in Shelf.allCases.flatMap({ finds[$0] ?? [] }) {
            lines.append("\(pile.kind.shelf.title), \(pile.kind.title): \(Bytes.text(pile.bytes)) in \(pile.items.count) \(pile.items.count == 1 ? "thing" : "things")")
            lines += pile.items.prefix(25).map { item in
                "    \(Bytes.text(item.bytes))  \(item.title) [\(item.place)] \(pile.fate(of: item))\(item.last.map { ", \($0.text(now: now).lowercased())" } ?? "")\(item.warning.map { ", \($0)" } ?? "")"
                    + (item.urls.count > 1 ? "; with " + item.urls.dropFirst().map(\.lastPathComponent).joined(separator: ", ") : "")
            }
        }
        // What every app left behind, by place and name, and when something was last written there:
        // whether the rules claim too much, and whether an app nobody opened really rests.
        let apps = Leftovers.apps(in: appFolders)
        var claimed: [String: [String]] = [:]
        lines.append("Apps that can go: \(apps.count)")
        for app in apps {
            let left = Leftovers.find(for: app, among: apps, library: home.appending(path: "Library"), system: URL(fileURLWithPath: "/Library"))
            for leftover in left { claimed[leftover.url.path, default: []].append(app.name) }
            let opened = Disk.lastOpened(app.url).map { Ago.text($0, now: now) } ?? "unknown"
            let newest = left.compactMap { (try? FileManager.default.attributesOfItem(atPath: $0.url.path)[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970) } }.max()
            lines.append("  \(app.name): opened \(opened), leftovers written \(newest.map { Ago.text($0, now: now) } ?? "never"); \(left.count) left"
                + (left.isEmpty ? "" : ": " + left.map { "\($0.place)/\($0.url.lastPathComponent)\($0.isSystemWide ? " (whole Mac)" : "")" }.joined(separator: ", ")))
        }
        let shared = claimed.filter { $0.value.count > 1 }
        lines.append(shared.isEmpty ? "Nothing is claimed by two apps." : "Claimed by more than one app: " + shared.map { "\($0.key) by \($0.value.joined(separator: " and "))" }.joined(separator: "; "))
        return lines.joined(separator: "\n")
    }

    /// Records the main display with its sound for three seconds into a file of its own, reads
    /// the movie back and removes it: `Forcequitter --check-record`.
    private static func record() -> String {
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
            if ScreenLock.isLocked { result.lines.append("The screen is locked.") }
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
    private static func speed() -> String {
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

    /// The connected displays, how each one is reached and where its settings stand:
    /// `Forcequitter --check-displays`. Reads only.
    private static func displays() -> String {
        // The survey answers on a queue of its own; a check has nothing else to do but wait for it.
        final class Answer: @unchecked Sendable { var monitors: [Monitor] = [] }
        let done = DispatchSemaphore(value: 0), answer = Answer()
        Task.detached {
            answer.monitors = await Monitors().survey()
            done.signal()
        }
        done.wait()
        let tells = "macOS \(Backlight.system.tells ? "tells" : "does not tell") when it changes the built-in display."
        return (answer.monitors.map { monitor in
            let readings = monitor.readings.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key) \($0.value.current)/\($0.value.maximum)" }
            let place = monitor.screen.isNative ? "built in" : "external"
            return "\(monitor.name ?? "Display \(monitor.id)") (\(place)): \(monitor.reach)" + (readings.isEmpty ? "" : ", " + readings.joined(separator: ", "))
        } + [tells]).joined(separator: "\n")
    }

    /// What macOS lets this app do right now, one line per permission: `Forcequitter --check-access`.
    /// Asks for nothing and changes nothing.
    private static func access() -> String {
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
        ].joined(separator: "\n")
    }

    /// One round trip through the real helper that changes nothing: `Forcequitter --check-helper`.
    /// Says in a line whether root access works, and if not, at which end it fails.
    private static func helper() -> String {
        switch (RootAccess.state, RootAccess.send(Hello())) {
        case (.unavailable, _): "This build has no team signature, so it cannot have root access."
        case (let state, .failure(let failure)): "Root access is \(state), and the helper did not answer: \(failure.rawValue)."
        case (let state, .success(let helper)):
            "Root access is \(state). The helper answers as user \(helper.user), speaks version \(helper.version) and serves: \(helper.namespaces.joined(separator: ", "))."
        }
    }

    /// Asks the helper to take the fans for a moment and give them straight back:
    /// `Forcequitter --check-fans`. Says whether this Mac hands them over and, if it does not, at
    /// which step and with what answer of its controller.
    private static func fans() -> String {
        guard let session = RootAccess.Session(onLoss: {}) else { return "This build has no team signature, so it cannot reach the helper." }
        defer { session.close() }
        // A speed of its own for each fan: whether one follows the other shows as well.
        guard case .success(let report) = session.send(FansCall.hold(.levels([0.3, 0.2]))) else {
            return "The helper did not answer. Root access is \(RootAccess.state)."
        }
        let heat = report.hottest.map { " Hottest sensor \(Int($0.rounded()))°." } ?? ""
        guard report.state == .held else {
            return "This Mac did not hand over its fans (\(report.state.rawValue)): \(report.detail ?? "no detail").\(heat)"
        }
        // Long enough for the helper to have looked after them a few times.
        Thread.sleep(forTimeInterval: 6)
        let later = try? session.send(FansCall.report).get(), speeds = SystemSensors().map { Thermometer(bus: $0).fans().map { String(Int($0.speed)) } } ?? []
        _ = session.send(FansCall.release)
        return ["This Mac hands over its fans: asked for \(report.targets.map { String(Int($0)) }.joined(separator: " and ")) rpm, and it took that.\(heat)",
                later?.state == .held ? "Still held six seconds later, turning at \(speeds.joined(separator: " and ")) rpm." : "Not held any more: \(later?.state.rawValue ?? "no answer"), \(later?.detail ?? "no detail").",
                "Given back to macOS."].joined(separator: "\n")
    }

    /// Looks at the network once and says what macOS let through at each step:
    /// `Forcequitter --check-radar`. No addresses, only how many.
    private static func radar() -> String {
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
}
