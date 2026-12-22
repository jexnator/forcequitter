import ForcequitterKit
import Foundation
import ProcessesCore
import Testing
import ToolsCore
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
    private var current: BatteryReading? = BatteryReading(charge: 90, isOnAdapter: true, cycles: 313, load: 11.4, adapterWatts: 96, temperature: 30.9, capacity: 60)
    private var opened = 0
    private var profile: EnergyProfile = [.battery: .automatic, .charger: .high]
    private var written: [EnergyProfile] = []
    var canDrain = true
    var worker: Worker?
    /// The helper takes a new energy mode.
    var takesEnergy = true

    var calls: [BatteryCall] { lock.withLock { asked } }
    var closes: Int { lock.withLock { closed } }
    var settingsOpened: Int { lock.withLock { opened } }
    var energy: [EnergyProfile] { lock.withLock { written } }

    /// Who looks after the Mac during a discharge: told when it falls asleep and when it is back.
    @MainActor var attendant: (@MainActor (Bool) -> Void)?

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
        BatteryModel.World(read: { self.lock.withLock { self.current } }, facts: { BatteryFacts(limit: 85, health: 82, condition: "Good") }, hardest: { _ in self.worker },
                           canDrain: canDrain, canSave: { true },
                           isSaving: { self.lock.withLock { self.profile[self.current?.isOnAdapter == true ? .charger : .battery] == .low } },
                           energyProfile: { self.lock.withLock { self.profile } },
                           setEnergy: { profile in
                               self.lock.withLock {
                                   guard self.takesEnergy else { return false }
                                   self.written.append(profile)
                                   self.profile.merge(profile) { _, new in new }
                                   return true
                               }
                           },
                           connect: { onLoss in
                               self.lock.withLock { self.loss = onLoss }
                               return HelperLine(send: { call in self.lock.withLock { self.asked.append(call); return self.reply } },
                                                 close: { self.lock.withLock { self.closed += 1; self.loss = nil } })
                           },
                           ask: { call in self.lock.withLock { self.asked.append(call); return self.later } },
                           attend: { onSleep in
                               self.attendant = onSleep
                               return { self.attendant = nil }
                           },
                           now: { Date(timeIntervalSinceReferenceDate: 0) },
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

    /// A time of day the way the model writes it, so many minutes after the clock of the bench.
    private func clock(_ minutes: Double) -> String {
        Date(timeIntervalSinceReferenceDate: minutes * 60).formatted(date: .omitted, time: .shortened)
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
        #expect(await headline(BatteryReading(charge: 85, isOnAdapter: true)) == Headline(title: "Held at 85 %.", detail: "The limit you set in macOS. The adapter powers the Mac."))
        #expect(await headline(BatteryReading(charge: 40, isCharging: true, isOnAdapter: true, minutesLeft: 48))
            == Headline(title: "Charging until about \(clock(50)).", detail: "50 min to go."))
        #expect(await headline(BatteryReading(charge: 62, minutesLeft: 192)) == Headline(title: "Lasts until about \(clock(190)).", detail: "3 h 10 min at this pace."))
        #expect(await headline(BatteryReading(charge: 62)) == Headline(title: "62 % left.", detail: "macOS is still working out how long."))
        // Little left is an event, and so is an adapter that cannot keep up.
        #expect(await headline(BatteryReading(charge: 10, minutesLeft: 24)) == Headline(title: "Lasts until about \(clock(25)).", detail: "25 min at this pace.", isAlert: true))
        #expect(await headline(BatteryReading(charge: 40, isOnAdapter: true, flow: -15, load: 43, supply: 28))
            == Headline(title: "The adapter is too weak.", detail: "The Mac draws more than it gives. The battery adds the rest.", isAlert: true))
        #expect(await headline(BatteryReading(charge: 70, isOnAdapter: true)) == Headline(title: "70 %, on the adapter.", detail: "It is not being charged right now."))
        context.watch(false)
        #expect(!pulse.isRunning)
        context.revoke()
    }

    @Test func aTimeIsWrittenAsRoughlyAsItIsKnown() {
        #expect([192, 45, 60, 118, 12, 7, 0].map(BatteryModel.span) == ["3 h 10 min", "45 min", "1 h", "2 h", "10 min", "7 min", "1 min"])
    }

    @Test func aDischargeRunsOverOneLineAndEndsByHangingUp() async {
        let bench = Bench(), (model, context) = model(bench, isLive: true)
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
        await settle { model.isDraining && model.reading != nil }
        #expect(bench.calls == [.drain(to: 60)] && model.states.map(\.title) == ["Down to 60 %"])
        #expect(model.headline == Headline(title: "Running on the battery.", detail: "Down to 60 %, then the adapter comes back."))
        // Thirty of a hundred parts of 60 Wh at 11.4 W.
        #expect(model.timeToTarget == 95 && context.notes == ["Keeps the Mac awake during a discharge"])
        // Another level while it runs goes over the same line.
        model.targetShare = 0.4
        model.setTarget()
        await settle { bench.calls.count == 2 }
        #expect(bench.calls.last == .drain(to: 50) && bench.closes == 0)

        model.states[0].end()
        #expect(!model.isDraining && bench.closes == 1 && bench.calls.count == 2 && bench.attendant == nil && context.notes.isEmpty)
        // The level is remembered, the discharge is not.
        let (next, _) = self.model(Bench(), isLive: true)
        #expect(next.target == 50 && !next.isDraining)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func whileTheMacSleepsTheAdapterIsBack() async throws {
        let bench = Bench(), (model, _) = model(bench)
        model.drain()
        await settle { model.isDraining }
        let attendant = try #require(bench.attendant)
        attendant(true)
        #expect(bench.closes == 1 && model.isDraining, "hung up, and to be taken up again")
        attendant(false)
        await settle { bench.calls.count == 2 }
        #expect(bench.calls == [.drain(to: 60), .drain(to: 60)] && model.isDraining && bench.closes == 1)
        // It woke up with the lid closed: that is the end of it.
        attendant(true)
        bench.answer(DrainReport(state: .shut, target: 60))
        attendant(false)
        await settle { model.notice != nil }
        #expect(!model.isDraining && model.headline == Headline(title: "Open the lid first.", detail: "On its battery, a closed Mac goes to sleep.", isAlert: true) && bench.attendant == nil)
        // Whoever stopped it is not woken into another one.
        attendant(false)
        #expect(bench.calls.count == 3)
    }

    @Test func aStopWhileItStartsIsAStop() async {
        let bench = Bench(), (model, _) = model(bench)
        model.drain()
        #expect(model.isBusy)
        model.stop()
        await settle { !model.isBusy }
        #expect(!model.isDraining && bench.closes == 1 && bench.attendant == nil && model.notice == nil)
    }

    @Test func theEndOfADischargeIsToldByTheLineGoingDown() async {
        let bench = Bench(), (model, _) = model(bench)
        model.drain()
        await settle { model.isDraining }
        bench.answer(nil, afterwards: DrainReport(state: .done, target: 60))
        bench.drop()
        await settle { model.notice != nil }
        #expect(!model.isDraining && model.headline == Headline(title: "Down to 60 %.", detail: "The adapter is back, and macOS charges it again."))
        #expect(BatteryModel.explanation(for: DrainReport(state: .done, target: 60), wasRunning: true, limit: 85).detail == "The adapter is back, and macOS charges up to 85 % again.")

        for (state, title) in [(DrainReport.State.warm, "The battery is warm."), (.shut, "Open the lid first."), (.refused, "This Mac holds on to its adapter."), (.idle, "The power adapter is back on.")] {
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
        #expect(locked.headline.title == "That needs root access." && locked.headline.offer != nil && bench.calls.isEmpty)
        locked.setSaving(true)
        #expect(locked.headline.title == "Low Power Mode needs root access." && locked.headline.offer != nil && !locked.isSaving && bench.energy.isEmpty)

        for (report, title) in [(DrainReport(state: .done, target: 60), "Already at 60 % or below."), (DrainReport(state: .refused), "This Mac holds on to its adapter."),
                                (DrainReport(state: .warm), "The battery is warm."), (DrainReport(state: .shut), "Open the lid first.")] {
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

    @Test func lowPowerModeIsSetForThePowerSourceInUseAndPutBackAsItWas() async {
        let bench = Bench(), (model, _) = model(bench)
        model.attention(true)
        await settle { model.reading != nil && model.canSave }
        model.setSaving(true)
        #expect(model.isSaving, "the switch does not wait for macOS")
        await settle { bench.energy.count == 1 }
        // On the adapter, where this Mac had High Power Mode.
        #expect(bench.energy == [[.charger: .low]])
        model.setSaving(false)
        await settle { bench.energy.count == 2 }
        #expect(bench.energy.last == [.charger: .high] && !model.isSaving)

        // On the battery it is the battery's.
        bench.set(BatteryReading(charge: 50))
        model.attention(true)
        await settle { model.reading?.isOnAdapter == false }
        model.setSaving(true)
        await settle { bench.energy.count == 3 }
        #expect(bench.energy.last == [.battery: .low])

        bench.takesEnergy = false
        model.setSaving(false)
        await settle { model.notice != nil }
        #expect(model.isSaving && model.headline.title == "Low Power Mode did not change." && model.headline.isAlert)
    }

    @Test func whoWorksHardestLeadsToWhereItCanBeEnded() async {
        let bench = Bench(), (model, context) = model(bench)
        bench.worker = Worker(path: "/Applications/Lanternfish.app", name: "Lanternfish", cores: 2.4)
        #expect(model.way == nil)
        var place: String?
        context.host.onWay = { module, target in
            guard module == "processes" else { return nil }
            return { place = target }
        }
        model.attention(true)
        await settle { model.hardest != nil }
        #expect(model.hardest?.name == "Lanternfish")
        model.way?()
        #expect(place == "load/Applications/Lanternfish.app")
    }

    @Test func thePaletteLeadsToTheSettingsAndStartsADischarge() async throws {
        let bench = Bench(), (model, _) = model(bench)
        try #require(model.commands(matching: "").first { $0.title == "Open Battery settings" }).run()
        #expect(bench.settingsOpened == 1 && !model.commands(matching: "").contains { $0.id == "battery.save" })
        try #require(model.commands(matching: "").first { $0.title == "Use the battery down to 60 %" }).run()
        await settle { model.isDraining }
        try #require(model.commands(matching: "").first { $0.title == "Back to the power adapter" }).run()
        #expect(!model.isDraining)

        model.attention(true)
        await settle { model.canSave && model.reading != nil }
        try #require(model.commands(matching: "").first { $0.title == "Low Power Mode" }).run()
        #expect(model.isSaving && model.commands(matching: "").contains { $0.title == "End Low Power Mode" })
    }
}
