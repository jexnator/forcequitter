import Foundation
import Observation
import SwiftUI
import Testing
@testable import ModuleKit

/// A module that does a little of everything the contract allows and writes down what happens to it.
@MainActor
@Observable
final class Probe: ForcequitterModule {
    @ObservationIgnored let context: ModuleContext
    var log: [String] = []
    var sought: [String?] = []
    var ticks = 0
    /// Stands for an intervention on the system, like keeping the Mac awake.
    var isAwake = false
    /// Stands for a setting of macOS that was changed once and stays.
    var isSettled = false
    var scope: Scope.ID = "first"

    init(context: ModuleContext) {
        self.context = context
    }

    func start() {
        log.append("start")
        context.sample(every: 2, "Samples every 2 s while open") { [weak self] in self?.ticks += 1 }
        context.hold("Watches something") { [weak self] in self?.log.append("released") }
    }

    func attention(_ isWatched: Bool) {
        log.append(isWatched ? "watched" : "unwatched")
    }

    func stop() {
        log.append("stop")
    }

    var headline: Headline { Headline(title: "Probe") }
    var scopes: [Scope] { [Scope(id: "first", title: "First"), Scope(id: "2", title: "The Other")] }

    var states: [ActiveState] {
        (isAwake ? [ActiveState(id: "awake", symbol: "cup.and.saucer", title: "Awake") { [weak self] in self?.isAwake = false }] : [])
            + (isSettled ? [ActiveState(id: "settled", symbol: "gearshape", title: "Settled", isLasting: true) { [weak self] in self?.isSettled = false }] : [])
    }

    func view() -> AnyView {
        AnyView(EmptyView())
    }

    func commands(matching query: String) -> [Command] {
        [Command(id: "probe.wake", title: "Keep awake", icon: .symbol("cup.and.saucer")) { [weak self] in self?.isAwake = true }]
    }

    func seek(_ query: String?) {
        sought.append(query)
    }
}

/// Builds registries around probes and keeps hold of what they create without keeping it alive.
@MainActor
final class Bench {
    let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    let pulse = Pulse()
    let host = ModuleHost(root: .off)
    private(set) var created = 0
    private var probes: [ModuleID: () -> Probe?] = [:]
    var availability = Availability.ready

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Modules with these names live in the palette only.
    var paletteOnly: Set<ModuleID> = []

    func manifest(_ id: ModuleID) -> ModuleManifest {
        ModuleManifest(id: id, title: id.rawValue.capitalized, symbol: "circle", summary: "A probe",
                       placement: paletteOnly.contains(id) ? .palette : .dock,
                       probe: { [weak self] in self?.availability ?? .ready }) { [weak self] context in
            let probe = Probe(context: context)
            self?.created += 1
            self?.probes[id] = { [weak probe] in probe }
            return probe
        }
    }

    func registry(_ ids: [ModuleID], defaults: [ModuleID] = []) -> Registry {
        Registry(manifests: ids.map(manifest), defaults: defaults, host: host, pulse: pulse, directory: directory)
    }

    func probe(_ id: ModuleID) -> Probe? {
        probes[id]?()
    }
}

@MainActor
@Suite struct RegistryTests {
    @Test func aModuleThatIsOffIsNotEvenCreated() {
        let bench = Bench()
        let registry = bench.registry(["a", "b"])
        #expect(bench.created == 0)
        #expect(registry.enabled.isEmpty && registry.dock.isEmpty && registry.current == nil)
        #expect(registry.holdings(of: "a").isEmpty)
        #expect(!bench.pulse.isRunning)
    }

    @Test func aLinkLeadsToAnyPageByWhatItsTabSays() throws {
        let bench = Bench(), registry = bench.registry(["a"], defaults: ["a"])
        let module = try #require(registry.module("a"))
        for (place, page) in [("the other", "2"), ("First", "first"), ("2", "2"), ("nowhere", "2"), ("", "2")] {
            module.visit(place)
            #expect(module.scope == page, "\(place)")
        }
    }

    @Test func switchingOnStartsItAndSwitchingOffLeavesNothingBehind() throws {
        let bench = Bench()
        let registry = bench.registry(["a"])
        registry.setEnabled("a", true)
        #expect(bench.probe("a")?.log == ["start"])
        #expect(registry.active == "a")
        // Switched on with the panel closed: it reacts to events and nothing ticks.
        #expect(registry.holdings(of: "a") == ["Watches something"])
        #expect(!bench.pulse.isRunning)

        registry.panel(isOpen: true)
        #expect(bench.probe("a")?.log == ["start", "watched"])
        #expect(registry.holdings(of: "a") == ["Watches something", "Samples every 2 s while open"])
        #expect(bench.pulse.period == 2)
        bench.pulse.beat()
        #expect(bench.probe("a")?.ticks == 1)

        // Covered by the palette it stays on screen and keeps its state, but nothing ticks.
        registry.panel(isOpen: true, isCovered: true)
        #expect(!bench.pulse.isRunning && bench.probe("a")?.log == ["start", "watched"])
        #expect(registry.holdings(of: "a") == ["Watches something"])
        registry.panel(isOpen: true)
        #expect(bench.pulse.isRunning && bench.probe("a")?.log == ["start", "watched"])

        registry.panel(isOpen: false)
        #expect(!bench.pulse.isRunning)
        registry.panel(isOpen: true)

        let context = try #require(bench.probe("a")?.context)
        weak let gone = bench.probe("a")
        registry.setEnabled("a", false)
        // It is told that nobody watches any more, then to stop, and then its holds are taken.
        #expect(gone == nil)
        #expect(registry.enabled.isEmpty && registry.active == nil && registry.current == nil)
        #expect(context.isClear)
        #expect(!bench.pulse.isRunning)

        // A context that was taken back hands out nothing: what is entered now is released at once.
        var released = false
        context.hold("too late") { released = true }
        context.sample(every: 1, "too late") {}
        #expect(released && context.isClear && !bench.pulse.isRunning)
    }

    @Test func stoppingHappensInOrder() {
        let bench = Bench()
        let registry = bench.registry(["a"], defaults: ["a"])
        registry.panel(isOpen: true)
        let probe = bench.probe("a")
        registry.setEnabled("a", false)
        #expect(probe?.log == ["start", "watched", "unwatched", "stop", "released"])
    }

    @Test func onlyTheModuleOnScreenMaySample() {
        let bench = Bench()
        let registry = bench.registry(["a", "b"], defaults: ["a", "b"])
        #expect(registry.dock.map(\.id) == ["a", "b"] && registry.active == "a")
        registry.panel(isOpen: true)
        bench.pulse.beat()
        #expect(bench.probe("a")?.ticks == 1 && bench.probe("b")?.ticks == 0)

        registry.show("b")
        bench.pulse.beat()
        #expect(bench.probe("a")?.ticks == 1 && bench.probe("b")?.ticks == 1)
        #expect(bench.probe("a")?.log.last == "unwatched" && bench.probe("b")?.log.last == "watched")

        // Switching off the module on screen moves on to the next one instead of showing nothing.
        registry.setEnabled("b", false)
        #expect(registry.active == "a" && bench.probe("a")?.log.last == "watched")
        registry.panel(isOpen: false)
        #expect(!bench.pulse.isRunning)
    }

    @Test func aModuleThatCannotRunHereStaysOffAndReturnsOnceItCan() {
        let bench = Bench()
        bench.availability = .unavailable("This Mac has no fans.")
        var registry = bench.registry(["a"])
        #expect(registry.availability(of: "a") == .unavailable("This Mac has no fans."))
        registry.setEnabled("a", true)
        #expect(registry.enabled.isEmpty && bench.created == 0)

        // The wish is remembered: the same Mac with the hardware attached runs it without asking again.
        bench.availability = .limited("Software dimming only.")
        registry = bench.registry(["a"])
        #expect(registry.enabled == ["a"] && bench.created == 1)
    }

    @Test func theChoiceOfModulesIsRemembered() {
        let bench = Bench()
        var registry = bench.registry(["a", "b", "c"], defaults: ["a"])
        #expect(registry.enabled == ["a"])
        registry.setEnabled("c", true)
        registry.setEnabled("a", false)

        registry = bench.registry(["a", "b", "c"], defaults: ["a"])
        #expect(registry.dock.map(\.id) == ["c"])
        // A module that no longer exists is simply forgotten.
        registry = bench.registry(["a", "b"], defaults: ["a"])
        #expect(registry.enabled.isEmpty)
    }

    @Test func aModuleOfThePaletteHasNoScreenButTakesPartInEverythingElse() {
        let bench = Bench()
        bench.paletteOnly = ["p"]
        let registry = bench.registry(["p", "a"], defaults: ["p", "a"])
        // It runs, but it is not in the dock and can never be the module on screen.
        #expect(registry.enabled == ["p", "a"] && registry.dock.map(\.id) == ["a"] && registry.active == "a")
        registry.show("p")
        #expect(registry.active == "a")
        registry.panel(isOpen: true)
        #expect(bench.probe("p")?.log == ["start"] && bench.probe("a")?.log == ["start", "watched"])

        // Its commands and what it is doing to the system count like anybody's.
        #expect(registry.commands(matching: "").map(\.manifest.id) == ["p", "a"])
        bench.probe("p")?.isAwake = true
        #expect(registry.states.count == 1)

        // Everyone hears what the palette is looking for, and when it closes.
        registry.seek("saf")
        registry.seek(nil)
        #expect(bench.probe("p")?.sought == ["saf", nil] && bench.probe("a")?.sought == ["saf", nil])

        // With only palette modules left there is nothing to show, and nothing breaks.
        registry.setEnabled("a", false)
        #expect(registry.active == nil && registry.current == nil && registry.enabled == ["p"])
        registry.setEnabled("a", true)
        #expect(registry.active == "a")
    }

    @Test func everythingBackToMacOSEndsEveryIntervention() throws {
        let bench = Bench()
        let registry = bench.registry(["a", "b"], defaults: ["a", "b"])
        #expect(registry.states.isEmpty)

        let offered = registry.commands(matching: "")
        #expect(offered.map(\.manifest.id) == ["a", "b"])
        offered.forEach { $0.command.run() }
        #expect(registry.states.map(\.title) == ["Awake", "Awake"])

        // One chip ends one intervention, the kill switch ends them all.
        try #require(registry.states.first).end()
        #expect(registry.states.count == 1)
        registry.revertAll()
        #expect(registry.states.isEmpty)
        #expect(bench.probe("a")?.isAwake == false && bench.probe("b")?.isAwake == false)
    }

    @Test func aSettingThatStaysIsNoNewsButGoesBackWithTheRest() {
        let bench = Bench()
        let registry = bench.registry(["a", "b"], defaults: ["a", "b"])
        bench.probe("a")?.isSettled = true
        #expect(registry.states.map(\.title) == ["Settled"] && registry.ongoing.isEmpty && !registry.isBusy("a"))
        bench.probe("a")?.isAwake = true
        #expect(registry.ongoing.map(\.title) == ["Awake"] && registry.isBusy("a") && !registry.isBusy("b"))
        registry.revertAll()
        #expect(registry.states.isEmpty && bench.probe("a")?.isSettled == false)
    }
}
