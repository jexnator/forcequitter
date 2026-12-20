import ForcequitterKit
import Foundation
import Testing
@testable import Battery
@testable import BatteryCore
@testable import ModuleKit

/// A battery and a helper that exist only here.
private final class Bench: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [BatteryCall] = []
    private var closed = 0
    private var loss: (@Sendable () -> Void)?
    private var reply: DrainReport? = DrainReport(state: .draining, target: 60)
    private var later: DrainReport? = DrainReport(state: .idle)
    private var current: BatteryReading? = BatteryReading(charge: 90, isOnAdapter: true, cycles: 313, load: 11.4, adapterWatts: 96, temperature: 30.9)
    var canDrain = true
    private var opened = 0

    var calls: [BatteryCall] { lock.withLock { asked } }
    var closes: Int { lock.withLock { closed } }
    var settingsOpened: Int { lock.withLock { opened } }

    func set(_ reading: BatteryReading?) { lock.withLock { current = reading } }

    func answer(_ report: DrainReport?, afterwards: DrainReport? = DrainReport(state: .idle)) {
        lock.withLock {
            reply = report
            later = afterwards
        }
    }

    func drop() {
        lock.withLock { let loss = self.loss; self.loss = nil; return loss }?()
    }

    var world: BatteryModel.World {
        BatteryModel.World(read: { self.lock.withLock { self.current } }, facts: { BatteryFacts(limit: 85, health: 82, condition: "Good") }, canDrain: canDrain,
                           connect: { onLoss in
                               self.lock.withLock { self.loss = onLoss }
                               return HelperLine(send: { call in self.lock.withLock { self.asked.append(call); return self.reply } },
                                                 close: { self.lock.withLock { self.closed += 1; self.loss = nil } })
                           },
                           ask: { call in self.lock.withLock { self.asked.append(call); return self.later } },
                           openSettings: { self.lock.withLock { self.opened += 1 } })
    }
}

@MainActor
@Suite(.serialized)
struct BatteryModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let pulse = Pulse()

    private func model(_ bench: Bench, root: RootAccess.State = .on, isLive: Bool = false) -> (BatteryModel, ModuleContext) {
        let context = ModuleContext(host: ModuleHost(root: root), directory: directory, pulse: pulse)
        return (BatteryModel(context: context, world: bench.world, isLive: isLive), context)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theHeadlineSaysWhereTheBatteryStands() async {
        let bench = Bench(), (model, context) = model(bench)
        #expect(model.headline == Headline(title: "One moment.", detail: "Asking the battery."))
        model.start()
        context.watch(true)
        model.attention(true)
        await settle { model.reading != nil && model.facts.limit != nil }
        #expect(pulse.period == 10 && context.notes == ["Reads the battery every 10 s"])
        #expect(model.headline == Headline(title: "90 %, above your limit.", detail: "macOS lets it run down to 85 % by itself."))

        func headline(_ reading: BatteryReading) async -> Headline {
            bench.set(reading)
            pulse.beat()
            await settle { model.reading == reading }
            return model.headline
        }
        #expect(await headline(BatteryReading(charge: 85, isOnAdapter: true)) == Headline(title: "Holding at 85 %.", detail: "macOS keeps the limit of 85 % you set."))
        #expect(await headline(BatteryReading(charge: 40, isCharging: true, isOnAdapter: true, minutesLeft: 48)) == Headline(title: "Charging, 40 %.", detail: "Full in 0:48."))
        #expect(await headline(BatteryReading(charge: 62, minutesLeft: 192)) == Headline(title: "62 % left.", detail: "About 3:12 at this pace."))
        #expect(await headline(BatteryReading(charge: 62)).detail == "macOS is still working out how long.")
        #expect(await headline(BatteryReading(charge: 70, isOnAdapter: true)) == Headline(title: "70 %, on the adapter.", detail: "The battery is not being charged."))
        context.watch(false)
        #expect(!pulse.isRunning)
        context.revoke()
    }

    @Test func aDischargeRunsOverOneLineAndEndsByHangingUp() async {
        let bench = Bench(), (model, _) = model(bench, isLive: true)
        model.targetShare = 0.5
        #expect(model.target == 60)
        model.targetShare = 0.07
        #expect(model.target == 25, "steps of five")
        model.targetShare = 2
        #expect(model.target == 95)
        model.targetShare = 0.534
        model.setTarget()
        #expect(model.target == 60 && bench.calls.isEmpty, "a level alone starts nothing")

        model.drain()
        await settle { model.isDraining }
        #expect(bench.calls == [.drain(to: 60)] && model.states.map(\.title) == ["Down to 60 %"])
        #expect(model.headline == Headline(title: "Running on the battery.", detail: "Down to 60 %, then the adapter comes back."))
        // Another level while it runs goes over the same line.
        model.targetShare = 0.4
        model.setTarget()
        await settle { bench.calls.count == 2 }
        #expect(bench.calls.last == .drain(to: 50) && bench.closes == 0)

        model.states[0].end()
        #expect(!model.isDraining && bench.closes == 1 && bench.calls.count == 2)
        // The level is remembered, the discharge is not.
        let (next, _) = self.model(Bench(), isLive: true)
        #expect(next.target == 50 && !next.isDraining)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func theEndOfADischargeIsToldByTheLineGoingDown() async {
        let bench = Bench(), (model, _) = model(bench)
        model.drain()
        await settle { model.isDraining }
        bench.answer(nil, afterwards: DrainReport(state: .done, target: 60))
        bench.drop()
        await settle { model.notice != nil }
        #expect(!model.isDraining && model.headline == Headline(title: "Down to 60 %.", detail: "The power adapter is back on."))

        for (state, title) in [(DrainReport.State.warm, "The battery is warm."), (.refused, "This Mac holds on to its adapter."), (.idle, "The power adapter is back on.")] {
            let other = Bench(), (next, _) = self.model(other)
            next.drain()
            await settle { next.isDraining }
            other.answer(nil, afterwards: DrainReport(state: state, target: 60))
            other.drop()
            await settle { next.notice != nil }
            #expect(next.headline.title == title && next.headline.isAlert && !next.isDraining)
        }
    }

    @Test func whatCannotStartSaysWhy() async {
        let bench = Bench(), (locked, _) = model(bench, root: .off)
        locked.drain()
        #expect(locked.headline.title == "That needs root access." && bench.calls.isEmpty)

        for (report, title) in [(DrainReport(state: .done, target: 60), "Already at 60 % or below."), (DrainReport(state: .refused), "This Mac holds on to its adapter."),
                                (DrainReport(state: .warm), "The battery is warm.")] {
            let other = Bench(), (model, _) = model(other)
            other.answer(report)
            model.drain()
            await settle { model.notice != nil }
            #expect(model.headline.title == title && !model.isDraining && other.closes == 1)
        }
        // A Mac without the switch is never asked.
        let plain = Bench()
        plain.canDrain = false
        let (model, _) = model(plain)
        model.drain()
        #expect(plain.calls.isEmpty && !model.commands(matching: "").contains { $0.id == "battery.drain" })
    }

    @Test func thePaletteLeadsToTheSettingsAndStartsADischarge() async throws {
        let bench = Bench(), (model, _) = model(bench)
        try #require(model.commands(matching: "").first { $0.title == "Open Battery settings" }).run()
        #expect(bench.settingsOpened == 1)
        try #require(model.commands(matching: "").first { $0.title == "Use the battery down to 60 %" }).run()
        await settle { model.isDraining }
        try #require(model.commands(matching: "").first { $0.title == "Back to the power adapter" }).run()
        #expect(!model.isDraining && BatteryModel.time(192) == "3:12" && BatteryModel.time(5) == "0:05")
    }
}
