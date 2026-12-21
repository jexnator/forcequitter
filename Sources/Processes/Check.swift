import AppKit
import ForcequitterKit
import ModuleKit
import ProcessesCore

/// What was force quit and is not back yet, and the start of one of them again:
/// `Forcequitter --check-restart <file> [name]`. Without a name it only reads.
public enum ProcessesCheck {
    public static func restart(_ name: String?) -> String {
        let entries = Endings(file: Files.home.appending(path: "ended.json")).load()
        var lines = [entries.isEmpty ? "Nothing waits to be started again." : "Ended since the Mac started and not back: \(entries.count)"]
        func state(_ entry: Ended) -> [String] {
            let isRunning = ProcessTable.snapshot().contains { entry.target.contains($0.path) }
            return ["  \(entry.name): \(isRunning ? "running" : "not running"), \(entry.processes) processes went with it; its jobs in the order they are loaded:"]
                + entry.order.map { "    \($0.service.domain)/\($0.service.label): \(Launchd.isLoaded($0.service) ? "loaded" : "not loaded")\($0.file == nil ? ", noted without a file" : "")" }
        }
        for entry in entries { lines += state(entry) }
        // The helper loads only what it unloaded itself: asked for a job it has no note of, it says so and loads nothing.
        if RootAccess.state == .on {
            let probe = "ch.jexnator.forcequitter.never-unloaded"
            switch RootAccess.send(ProcessesCall.reload([probe])) {
            case .success(let outcome): lines.append("The helper, asked for a job it never unloaded: \(outcome.refused?.first.map { "it \($0.explanation)" } ?? "no refusal"), \(outcome.loaded?.count ?? 0) loaded.")
            case .failure(let failure): lines.append("The helper did not answer the question: \(failure.rawValue).")
            }
        }
        guard let name else { return lines.joined(separator: "\n") }
        guard let entry = entries.first(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) else {
            return (lines + ["No program of the name \(name) is on the list."]).joined(separator: "\n")
        }
        let root = RootAccess.state
        lines.append("Starting \(entry.name) again, root access \(root == .on ? "on" : "off").")
        let refused = Engine.reload(entry, escalate: root == .on)
        lines += refused.map { "  Not loaded: \($0.label) \($0.explanation)." }
        // The interface comes up by its own job, or is opened like from the Finder.
        let bringsItselfUp = entry.order.contains { $0.program?.hasPrefix(entry.target.path + "/Contents/MacOS/") == true && !refused.map(\.label).contains($0.service.label) }
        var isUp = Engine.isRunning(entry.target, waiting: bringsItselfUp)
        if !isUp, entry.isApp {
            lines.append("  No job of its own brought it up: opening it.")
            isUp = NSWorkspace.shared.open(URL(fileURLWithPath: entry.target.path)) && Engine.isRunning(entry.target, waiting: true)
        }
        lines.append(refused.isEmpty && (isUp || !entry.isApp) ? "\(entry.name) is back." : "\(entry.name) is \(isUp ? "running" : "not running"), with \(refused.count) of \(entry.jobs.count) jobs not loaded.")
        return (lines + ["After that:"] + state(entry)).joined(separator: "\n")
    }
}
