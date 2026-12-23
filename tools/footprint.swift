// Measures what an installed Forcequitter costs: size on disk, memory, processor time, energy and wakeups.
//
//   swift tools/footprint.swift [/Applications/Forcequitter.app] [seconds per idle sample]
//
// The app is measured twice. First a clean copy of its state (empty block list, default modules)
// in a temporary folder, which shows what the code costs by itself. Then the way it really runs
// on this Mac, with the user's own settings. The running instance is quit for the measurement
// and started again at the end. The panel opens twice on screen while this runs.
//
// Leave the Mac alone meanwhile: a row measured while keys or the pointer were in use is marked.

import AppKit
import Darwin
import IOKit.pwr_mgt

let arguments = Array(CommandLine.arguments.dropFirst())
let bundle = arguments.first ?? "/Applications/Forcequitter.app"
let seconds = arguments.dropFirst().first.flatMap(Double.init) ?? 60
let identifier = "ch.jexnator.forcequitter"
let executable = bundle + "/Contents/MacOS/Forcequitter"

nonisolated(unsafe) var wasDisturbed = false

struct Usage {
    let processor: Double
    let wakeups: UInt64
    let memory: Double
    /// In millijoules. Says more than processor time: a slow core takes longer for the same work,
    /// and less energy. Zero where the processor does not count it.
    let energy: Double
}

/// Totals since the process started, straight from the kernel's accounting.
func usage(of pid: pid_t) -> Usage? {
    var info = rusage_info_v6()
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
    }
    guard status == 0 else { return nil }
    // Processor time is counted in Mach time units, which are not nanoseconds on Apple silicon.
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    let nanoseconds = Double(info.ri_user_time + info.ri_system_time) * Double(timebase.numer) / Double(timebase.denom)
    return Usage(processor: nanoseconds / 1e9, wakeups: info.ri_pkg_idle_wkups + info.ri_interrupt_wkups,
                 memory: Double(info.ri_phys_footprint) / 1_048_576, energy: Double(info.ri_energy_nj) / 1e6)
}

/// What the process used over a stretch of time, and whether the Mac was left alone meanwhile.
func sample(_ pid: pid_t, for seconds: Double) -> (milliseconds: Double, energy: String, wakeups: UInt64, memory: Double, mark: String)? {
    guard let before = usage(of: pid) else { return nil }
    Thread.sleep(forTimeInterval: seconds)
    guard let after = usage(of: pid) else { return nil }
    let everything = CGEventType(rawValue: ~0)!
    let disturbed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: everything) < seconds
    if disturbed { wasDisturbed = true }
    return ((after.processor - before.processor) * 1000, after.energy > 0 ? String(format: "%.1f mJ", after.energy - before.energy) : "not counted",
            after.wakeups - before.wakeups, after.memory, disturbed ? " *" : "")
}

/// Waits until the process has stopped working off its start, e.g. the first check of the block list.
func settle(_ pid: pid_t) {
    Thread.sleep(forTimeInterval: 6)
    var quiet = 0
    for _ in 0..<30 where quiet < 2 {
        guard let before = usage(of: pid) else { return }
        Thread.sleep(forTimeInterval: 2)
        guard let after = usage(of: pid) else { return }
        quiet = after.processor - before.processor < 0.002 ? quiet + 1 : 0
    }
}

func running() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
}

func quit() {
    running().forEach { $0.terminate() }
    let deadline = Date().addingTimeInterval(5)
    while !running().isEmpty, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
    running().forEach { $0.forceTerminate() }
    Thread.sleep(forTimeInterval: 0.5)
}

@discardableResult
func run(_ tool: String, _ arguments: [String]) -> Process? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    return process
}

/// True while the panel is on screen: a window of the app on the status bar level that is taller
/// than the status item itself.
func panelIsOpen(_ pid: pid_t) -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? []
    return windows.contains { window in
        guard window[kCGWindowOwnerPID] as? pid_t == pid, window[kCGWindowLayer] as? Int == 25,
              let bounds = window[kCGWindowBounds] as? [String: CGFloat] else { return false }
        return bounds["Height", default: 0] > 100
    }
}

func kilobytes(_ path: String) -> Int {
    let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
    return (size + 1023) / 1024
}

func measure(_ label: String, pid: pid_t) -> [String] {
    var lines: [String] = []
    func number(_ value: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", value) }

    settle(pid)
    if let idle = sample(pid, for: seconds) {
        lines.append("| \(label), idle\(idle.mark) | \(number(idle.memory)) MB | \(number(idle.milliseconds)) ms in \(Int(seconds)) s | \(idle.energy) | \(idle.wakeups) |")
    }
    // The link brings up the panel, like a click on the status item.
    run("/usr/bin/open", ["-g", "forcequitter://show"])?.waitUntilExit()
    Thread.sleep(forTimeInterval: 2)
    guard panelIsOpen(pid) else {
        lines.append("| \(label), panel open | not measured: the panel did not open | | | |")
        return lines
    }
    if let open = sample(pid, for: 15) {
        lines.append("| \(label), panel open\(open.mark) | \(number(open.memory)) MB | \(number(open.milliseconds / 150, 2)) % of a core | \(open.energy) in 15 s | \(open.wakeups) in 15 s |")
    }
    run("/usr/bin/open", ["-g", "forcequitter://hide"])?.waitUntilExit()
    Thread.sleep(forTimeInterval: 3)
    guard !panelIsOpen(pid) else {
        lines.append("| \(label), idle after use | not measured: the panel stayed open | | | |")
        return lines
    }
    if let after = sample(pid, for: seconds) {
        lines.append("| \(label), idle after use\(after.mark) | \(number(after.memory)) MB | \(number(after.milliseconds)) ms in \(Int(seconds)) s | \(after.energy) | \(after.wakeups) |")
    }
    return lines
}

guard FileManager.default.isExecutableFile(atPath: executable) else {
    FileHandle.standardError.write(Data("No Forcequitter at \(bundle). Run `make install` first.\n".utf8))
    exit(1)
}
let info = NSDictionary(contentsOfFile: bundle + "/Contents/Info.plist")
let version = info?["CFBundleShortVersionString"] as? String ?? "?"
let wasRunning = !running().isEmpty
var table = ["| State | Memory | Processor time | Energy | Wakeups |", "|---|---|---|---|---|"]

// A sleeping display would keep the panel from opening.
var awake: IOPMAssertionID = 0
IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                            "Forcequitter footprint measurement" as CFString, &awake)
defer { IOPMAssertionRelease(awake) }

// 1. Clean state in a folder of its own: what the code costs by itself.
quit()
let home = FileManager.default.temporaryDirectory.appendingPathComponent("forcequitter-footprint-\(getpid())").path
run("/usr/bin/open", ["-g", "--env", "FORCEQUITTER_HOME=\(home)", bundle])?.waitUntilExit()
Thread.sleep(forTimeInterval: 2)
if let pid = running().first?.processIdentifier {
    table += measure("Clean state", pid: pid)
}
quit()
try? FileManager.default.removeItem(atPath: home)

// 2. The way it runs on this Mac, with the user's own block list and modules.
run("/usr/bin/open", ["-g", bundle])?.waitUntilExit()
Thread.sleep(forTimeInterval: 2)
if let pid = running().first?.processIdentifier {
    table += measure("Own settings", pid: pid)
}
if !wasRunning { quit() }

let helper = bundle + "/Contents/MacOS/ForcequitterHelper"
let du = Pipe(), tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/du")
tool.arguments = ["-sk", bundle]
tool.standardOutput = du
try? tool.run()
tool.waitUntilExit()
let total = String(decoding: du.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\t").first.map(String.init) ?? "?"

print("Forcequitter \(version) at \(bundle)")
print("Bundle \(total) KB (app \(kilobytes(executable)) KB, helper \(kilobytes(helper)) KB)\n")
print(table.joined(separator: "\n"))
if wasDisturbed { print("\n* The Mac was in use during this sample, so other programs were starting and the number is too high.") }
