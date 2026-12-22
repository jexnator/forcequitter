import Foundation
import Testing

/// Rules of the architecture that the compiler cannot check, checked against the sources.
@Suite struct LintTests {
    /// Folders that may use clocks and system hooks directly: the kits that hand them out, the
    /// shell, the helper, and the widget extension, which is a process of its own that macOS starts
    /// for one refresh and ends again. Everything else is a module.
    private let exempt: Set<String> = ["ModuleKit", "ForcequitterKit", "DesignKit", "Forcequitter", "ForcequitterHelper", "ForcequitterWidgets"]

    /// What a module must not reach for: it would run or linger outside its ledger.
    private let clocks = ["Timer.", "Timer(", "makeTimerSource", "DispatchSourceTimer", "CFRunLoopTimer", "Task.sleep", "Thread.sleep",
                          "asyncAfter", "CGEvent.tapCreate", "CGEventTapCreate", "addGlobalMonitorForEvents", "addLocalMonitorForEvents"]

    /// Reviewed exceptions, each with the reason it is not a clock.
    private let reviewed: [String: Set<String>] = [
        // One shot, set off by a kernel event: it batches a burst of forks into a single scan.
        "ProcessesCore/Sentinel.swift": ["asyncAfter"],
        // Checks run from the command line instead of the app: the span between their two looks.
        "Processes/Check.swift": ["Thread.sleep"],
        "Telemetry/Check.swift": ["Task.sleep"],
        "Boost/Check.swift": ["Task.sleep", "Thread.sleep"],
        // Runs inside the helper, never in the app: a bounded wait between attempts while macOS
        // lets go of the fans.
        "FansCore/FanControl.swift": ["Thread.sleep"],
        "BatteryCore/Drain.swift": ["Thread.sleep"],
        // One bounded wait inside a look at the network the user asked for, off the main
        // thread: the moment devices need to answer.
        "RadarCore/Device.swift": ["Thread.sleep"],
        // One shot inside the same look: lets go of the connection that makes macOS ask its
        // question about the local network.
        "RadarCore/Probes.swift": ["asyncAfter"],
    ]

    private var sources: [(file: String, lines: [Substring])] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return files.filter { $0.pathExtension == "swift" }.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            return (String(url.path.dropFirst(root.path.count + 1)), code)
        }
    }

    @Test func modulesGetTheirClocksFromTheContextOnly() {
        let scanned = sources.filter { !exempt.contains(String($0.file.split(separator: "/")[0])) }
        // The scan has to have seen the modules, or it proves nothing.
        #expect(scanned.contains { $0.file == "Processes/ProcessesModel.swift" } && scanned.contains { $0.file == "ProcessesCore/Sentinel.swift" })
        let offences = scanned.flatMap { source in
            clocks.filter { clock in
                reviewed[source.file]?.contains(clock) != true && source.lines.contains { $0.contains(clock) }
            }.map { "\(source.file) uses \($0)" }
        }
        #expect(offences.isEmpty, "Modules take clocks and hooks from their ModuleContext: \(offences)")
        // An exception that no longer applies has to go.
        for (file, tokens) in reviewed {
            let lines = sources.first { $0.file == file }?.lines ?? []
            #expect(tokens.allSatisfy { token in lines.contains { $0.contains(token) } }, "Stale exception for \(file)")
        }
    }

    @Test func whatTheHelperLinksStaysFreeOfUserInterfaceCode() {
        let privileged = sources.filter { $0.file.split(separator: "/")[0].hasSuffix("Core") || $0.file.hasPrefix("ForcequitterKit/") || $0.file.hasPrefix("ForcequitterHelper/") }
        #expect(privileged.count > 8)
        let offences = privileged.filter { source in
            source.lines.contains { ["import SwiftUI", "import AppKit", "import DesignKit", "import ModuleKit"].contains($0.trimmingCharacters(in: .whitespaces)) }
        }.map(\.file)
        #expect(offences.isEmpty, "Runs as root, so it links no interface code: \(offences)")
    }
}
