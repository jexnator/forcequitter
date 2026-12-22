import ForcequitterKit
import Foundation
import ProcessesCore
import TelemetryCore

/// What the module reads on this Mac, next to what the tools of macOS say about the same three
/// seconds, without the panel: `Forcequitter --check-telemetry`. Reads only.
public enum TelemetryCheck {
    public static func report() -> String {
        final class Notes: @unchecked Sendable { var text = "" }
        let notes = Notes(), done = DispatchSemaphore(value: 0)
        Task.detached {
            notes.text = await compare()
            done.signal()
        }
        done.wait()
        return notes.text
    }

    private static func compare() async -> String {
        let telemetry = Telemetry(), meter = TakerMeter()
        let top = Task.detached { Tool.run("/usr/bin/top", ["-l", "2", "-s", "3", "-n", "0"]) ?? "" }
        _ = await telemetry.snapshot()
        _ = await meter.takers()
        try? await Task.sleep(for: .seconds(3))
        // Together, as in the panel: a burst between two measurements would show in only one of them.
        async let busy = meter.takers()
        let now = await telemetry.snapshot(), pages = Tool.run("/usr/bin/vm_stat", []) ?? "", takers = await busy, told = await top.value

        // The second of the two looks: the first one is the average since the Mac started.
        let idle = told.split(separator: "\n").last { $0.hasPrefix("CPU usage") }?.split(separator: " ").dropLast().last.flatMap { Double($0.dropLast()) }
        func page(_ label: String) -> Double {
            pages.split(separator: "\n").first { $0.contains(label) }?.split(separator: " ").last.flatMap { Double($0.filter(\.isNumber)) } ?? 0
        }
        let memory = (page("Anonymous pages") - page("Pages purgeable") + page("Pages wired down") + page("occupied by compressor")) * Double(getpagesize())
        let ports = Ports.listening(), own = Set(ports.filter(\.isOwn).map(\.id))
        let listed = Set((Tool.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpn"]) ?? "").split(separator: "\n").reduce(into: (pid: "", ids: [String]())) { found, line in
            if line.hasPrefix("p") { found.pid = String(line.dropFirst()) } else if line.hasPrefix("n") { found.ids.append("\(line.split(separator: ":").last ?? "")-\(found.pid)") }
        }.ids)
        func who(_ list: [Taker], _ write: (Double) -> String) -> String { list.isEmpty ? "nobody stands out" : list.map { "\($0.name) \(write($0.amount))" }.joined(separator: ", ") }
        return ["Processor \(Format.percent(now.load)), top says \(idle.map { Format.percent(1 - $0 / 100) } ?? "nothing"). Most: \(who(takers.processor) { Format.cores($0) + " cores" }).",
                "Memory \(Format.size(Double(now.memoryUsed))), by the pages of vm_stat \(Format.size(memory)). Pressure \(now.pressure), swap \(Format.size(Double(now.swapUsed))). Most: \(who(takers.memory, Format.size)).",
                "Graphics \(now.graphics.map(Format.percent) ?? "not told"). Most: \(who(takers.graphics, Format.percent)).",
                "Network \(Format.rate(now.received)) in, \(Format.rate(now.sent)) out. Most: \(who(takers.network, Format.rate)).",
                "Hottest core \(now.temperatures.processor.map(Format.degrees) ?? "not told"), fans \(now.fans.isEmpty ? "none" : now.fans.map { "\(Int($0.speed)) rpm\($0.isHeld ? " held" : "")" }.joined(separator: ", ")).",
                "\(ports.count) ports, \(ports.filter { !$0.isLocal }.count) of them open to the network, \(own.count) held by programs of this user; lsof lists \(listed.count) of those, \(own.symmetricDifference(listed).count) differ.",
                "Services of macOS among them: " + (Set(ports.compactMap(\.service?.rawValue)).sorted().joined(separator: ", ")) + "."].joined(separator: "\n")
    }
}
