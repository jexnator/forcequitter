import Foundation
import Testing
import TestSupport
@testable import ForcequitterKit

@Suite(.serialized)
struct PacketFilterTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func filter(_ anchor: PacketFilter.Anchor, _ machine: FakeFilter) -> PacketFilter {
        PacketFilter(anchor, run: machine.run, base: { FakeFilter.base }, directory: directory)
    }

    @Test func aSetIsLoadedHookedInAndSwitchesTheFilterOn() {
        let machine = FakeFilter(), radar = filter(.radar, machine)
        #expect(radar.rules.isEmpty && !radar.isRunning)
        #expect(radar.load("block drop in quick from 10.0.0.9 to any\n") && radar.isRunning)
        // In this order: the rules into their own set, the set hooked in, the filter switched on.
        #expect(machine.log.filter { !$0.contains(" -s ") } == ["pfctl -a \(PacketFilter.Anchor.radar.name) -f -", "pfctl -f -", "pfctl -E"])
        // Hooked in after the system's own filter rules, before anything is loaded.
        #expect(machine.loaded == "scrub-anchor \"com.apple/*\"\nanchor \"com.apple/*\"\nanchor \"ch.jexnator.forcequitter.radar\"\nload anchor \"com.apple\" from \"/etc/pf.anchors/com.apple\"\n")
        // Other rules for the same set replace the old ones, and no second reference is taken.
        #expect(radar.load("block drop in quick from 10.0.0.7 to any\n") && machine.rules(in: .radar).contains("10.0.0.7") && !machine.rules(in: .radar).contains("10.0.0.9"))
        #expect(machine.log.filter { $0 == "pfctl -E" }.count == 1)

        radar.clear()
        #expect(radar.rules.isEmpty && !machine.isEnabled && machine.loaded == FakeFilter.base, "back to exactly what macOS loads at boot")
        // Clearing what is not there is harmless.
        radar.clear()
        #expect(!machine.isEnabled && machine.loaded == FakeFilter.base)
    }

    @Test func twoSetsStandNextToEachOtherAndNeitherTakesTheOtherDown() {
        let machine = FakeFilter(), lockdown = filter(.lockdown, machine), radar = filter(.radar, machine)
        #expect(radar.load("block drop in quick from 10.0.0.9 to any\n") && lockdown.load("block drop quick all\n"))
        // The lockdown is asked first, whichever came first: nothing a later set lets through gets past it.
        let hooks = machine.loaded.split(separator: "\n").filter { $0.contains("forcequitter") }
        #expect(hooks == ["anchor \"ch.jexnator.forcequitter.lockdown\"", "anchor \"ch.jexnator.forcequitter.radar\""])

        // The fence comes down: the lockdown stays hooked in, and the filter stays on.
        radar.clear()
        #expect(machine.loaded.contains("forcequitter.lockdown") && !machine.loaded.contains("forcequitter.radar") && machine.isEnabled && lockdown.isRunning)
        #expect(!lockdown.rules.isEmpty)
        // And the other way round.
        #expect(radar.load("block drop in quick from 10.0.0.9 to any\n"))
        lockdown.clear()
        #expect(machine.loaded.contains("forcequitter.radar") && !machine.loaded.contains("forcequitter.lockdown") && machine.isEnabled && !radar.rules.isEmpty)
        radar.clear()
        #expect(!machine.isEnabled && machine.loaded == FakeFilter.base)
    }

    @Test func neverHalfOfIt() {
        for step in ["-a ch.jexnator.forcequitter.radar -f", "-f -", "-E"] {
            let machine = FakeFilter(), radar = filter(.radar, machine)
            machine.broken = [step]
            #expect(!radar.load("block drop in quick from 10.0.0.9 to any\n"), "\(step)")
            machine.broken = []
            #expect(radar.rules.isEmpty && !machine.isEnabled && machine.loaded == FakeFilter.base, "\(step)")
        }
    }

    @Test func hooksAndReferencesAreReadStrictly() {
        #expect(PacketFilter.Anchor.lockdown.name == "ch.jexnator.forcequitter.lockdown" && PacketFilter.Anchor.radar.name == "ch.jexnator.forcequitter.radar")
        // Hooking in twice leaves one hook; rules without any anchor get it at the end; no set, no hook.
        let once = PacketFilter.hooked("anchor \"com.apple/*\"\n", with: [.radar])
        #expect(PacketFilter.hooked(once, with: [.radar]).components(separatedBy: "forcequitter.radar").count == 2)
        #expect(PacketFilter.hooked("", with: [.lockdown]).trimmingCharacters(in: .whitespacesAndNewlines) == "anchor \"ch.jexnator.forcequitter.lockdown\"")
        #expect(PacketFilter.hooked(once, with: []) == "anchor \"com.apple/*\"\n" && PacketFilter.hooked("a\n\n\n", with: []) == "a\n")
        #expect(PacketFilter.token(in: "pf enabled\nToken : 123456\n") == "123456")
        #expect(PacketFilter.token(in: "pf enabled\n") == nil && PacketFilter.token(in: "Token : 12; rm -rf /\n") == nil && PacketFilter.token(in: "Token : \n") == nil)
    }
}
