import AppKit
import BoostCore
import ForcequitterKit
import Foundation

/// What holding back does on this very Mac, and what a change of apps costs, without the panel:
/// `Forcequitter --check-boost`. The one program that is held back is started here for that and
/// ended afterwards; of everything else it only counts.
@MainActor
public enum BoostCheck {
    public static func report() -> String {
        [restraints(), change(), cores()].joined(separator: "\n")
    }

    /// Slows and freezes a program that does nothing but work.
    private static func restraints() -> String {
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
        worker.arguments = ["BEGIN { while (1) i++ }"]
        guard (try? worker.run()) != nil else { return "The program to try it on could not be started." }
        let pid = worker.processIdentifier
        defer { kill(pid, SIGKILL) }
        func state(_ name: String) -> String {
            // The change takes a moment to reach every thread.
            Thread.sleep(forTimeInterval: 0.2)
            func times() -> (all: UInt64, fast: UInt64) { (FastTime.read([pid], isMixed: false)[pid] ?? 0, FastTime.read([pid])[pid] ?? 0) }
            let before = times(), start = ProcessInfo.processInfo.systemUptime
            Thread.sleep(forTimeInterval: 0.8)
            let after = times(), seconds = (ProcessInfo.processInfo.systemUptime - start) * 1e9
            return String(format: "%@: %.2f cores, %.2f of them fast.", name, Double(after.all - before.all) / seconds, Double(after.fast - before.fast) / seconds)
        }
        var lines = [state("Left alone")]
        Throttle.apply(.background, to: pid)
        lines.append(state("Slowed"))
        Throttle.lift(.background, from: pid)
        Throttle.apply(.frozen, to: pid)
        lines.append(state("Frozen"))
        Throttle.lift(.frozen, from: pid)
        lines.append(state("Let go"))
        return lines.joined(separator: "\n")
    }

    /// What has to be looked at when another app comes to the front.
    private static func change() -> String {
        let world = BoostModel.World.real()
        func timed<Result>(_ work: () -> Result) -> (Result, String) {
            let start = ProcessInfo.processInfo.systemUptime, result = work()
            return (result, String(format: "%.1f ms", (ProcessInfo.processInfo.systemUptime - start) * 1000))
        }
        // The first look at each of them opens a line to macOS that stays open.
        _ = (world.apps(), world.audible(), world.gatekeepers())
        let (apps, listed) = timed { world.apps() }
        let heads = apps.map { Family.Head(pid: $0.pid, bundle: $0.path.hasSuffix(".app") ? $0.path : nil) }
        let (families, sorted) = timed { world.families(heads) }
        let (spared, asked) = timed { (world.audible(), world.gatekeepers()) }
        let menuBar = apps.count(where: \.isInMenuBar)
        return "\(apps.count - menuBar) apps with windows and \(menuBar) in the menu bar (\(listed)), \(families.values.joined().count) processes of theirs (\(sorted)), "
            + "\(spared.0.count) with sound, \(spared.1.count) that handle keys (\(asked))."
    }

    /// Who has the fast cores, by the same figures as the page.
    private static func cores() -> String {
        let world = BoostModel.World.real(), front = world.front(), apps = world.apps()
        let heads = apps.map { Family.Head(pid: $0.pid, bundle: $0.path.hasSuffix(".app") ? $0.path : nil) }
        final class Answer: @unchecked Sendable { var load: CoreLoad? }
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        Task.detached {
            _ = await world.measure(heads)
            try? await Task.sleep(for: .seconds(1))
            answer.load = await world.measure(heads)
            done.signal()
        }
        done.wait()
        guard let load = answer.load else { return "The fast cores could not be read." }
        let ahead = front.flatMap { load.families[$0] } ?? 0, sum = load.families.values.reduce(0, +)
        return String(format: "%d %@cores, %.1f busy: %.1f with the app in front, %.1f with other apps, %.1f with macOS and the rest.",
                      load.count, load.isMixed ? "fast " : "", load.busy, ahead, sum - ahead, max(load.busy - sum, 0))
    }
}
