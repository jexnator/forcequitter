import ForcequitterKit
import Foundation
import Hardware
import Testing
@testable import Fans
@testable import FansCore
@testable import ModuleKit

/// A helper that exists only here, and a record of what it was asked.
private final class Bench: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [FansCall] = []
    private var closed = 0
    private var loss: (@Sendable () -> Void)?
    private var reply: FanReport? = FanReport(state: .held, targets: [5779, 6241])
    private var later: FanReport? = FanReport(state: .system)
    var hasHelper = true

    var calls: [FansCall] { lock.withLock { asked } }
    var closes: Int { lock.withLock { closed } }
    var isConnected: Bool { lock.withLock { loss != nil } }

    func answer(_ report: FanReport?, afterwards: FanReport? = FanReport(state: .system)) {
        lock.withLock {
            reply = report
            later = afterwards
        }
    }

    /// The helper hangs up, as it does when it takes the fans back.
    func drop() {
        lock.withLock { let loss = self.loss; self.loss = nil; return loss }?()
    }

    var world: FansModel.World {
        FansModel.World(read: { ([Fan(speed: 1800, minimum: 1200, maximum: 5779), Fan(speed: 1750, minimum: 1200, maximum: 6241)], 61) },
                        connect: { onLoss in
                            guard self.hasHelper else { return nil }
                            self.lock.withLock { self.loss = onLoss }
                            return FansModel.Line(send: { call in self.lock.withLock { self.asked.append(call); return self.reply } },
                                                  close: { self.lock.withLock { self.closed += 1; self.loss = nil } })
                        },
                        ask: { call in self.lock.withLock { self.asked.append(call); return self.later } })
    }
}

@MainActor
@Suite(.serialized)
struct FansModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let pulse = Pulse()

    private func model(_ bench: Bench, root: RootAccess.State = .on, isLive: Bool = false) -> (FansModel, ModuleContext) {
        let context = ModuleContext(host: ModuleHost(root: root), directory: directory, pulse: pulse)
        return (FansModel(context: context, world: bench.world, isLive: isLive), context)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func aPresetIsHeldOverOneLineAndGivenBackByHangingUp() async {
        let bench = Bench(), (model, _) = model(bench)
        #expect(model.headline.title == "macOS runs the fans." && model.states.isEmpty && !bench.isConnected)

        model.choose(.full)
        await settle { model.preset == .full }
        #expect(bench.calls == [.hold(.level(1))] && model.targets == [5779, 6241] && bench.isConnected)
        #expect(model.states.map(\.title) == ["Fans: Full"] && model.headline.title == "The fans give everything.")

        // Another preset goes over the same line.
        model.choose(.cool)
        await settle { model.preset == .cool }
        #expect(bench.calls == [.hold(.level(1)), .hold(FanPreset.coolCurve)] && bench.closes == 0)

        // Back to macOS takes no call at all: the helper lets go when the line ends.
        model.states[0].end()
        #expect(model.preset == .system && bench.closes == 1 && !bench.isConnected && model.targets.isEmpty)
        #expect(bench.calls.count == 2)
    }

    @Test func theCustomSpeedIsRememberedAndAppliedWhenTheKnobIsLetGo() async {
        let bench = Bench(), (model, _) = model(bench, isLive: true)
        model.level = 0.35
        model.setLevel()
        #expect(bench.calls.isEmpty, "a speed alone takes no fans")
        model.choose(.custom)
        await settle { model.preset == .custom }
        model.level = 0.8
        model.setLevel()
        await settle { bench.calls.count == 2 }
        #expect(bench.calls == [.hold(.level(0.35)), .hold(.level(0.8))])
        #expect(model.headline.title == "The fans hold 80 %.")

        // The speed survives a restart; the preset deliberately does not.
        let (next, _) = self.model(Bench(), isLive: true)
        #expect(next.level == 0.8 && next.preset == .system)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func withoutRootNothingIsAsked() {
        let bench = Bench(), (model, _) = model(bench, root: .off)
        model.choose(.full)
        #expect(model.preset == .system && bench.calls.isEmpty && !bench.isConnected)
        #expect(model.headline.title == "Fans need root access." && model.headline.isAlert)

        let unreachable = Bench()
        unreachable.hasHelper = false
        let (other, _) = self.model(unreachable)
        other.choose(.full)
        #expect(other.headline.title == "The helper is out of reach." && other.preset == .system)
    }

    @Test func aMacThatSaysNoKeepsItsFansAndTheReasonIsShown() async {
        for (state, title) in [(FanReport.State.refused, "This Mac keeps its fans to itself."), (.tooHot, "Too hot. macOS has the fans."),
                               (.noSensors, "No temperature to watch.")] {
            let bench = Bench(), (model, _) = model(bench)
            bench.answer(FanReport(state: state))
            model.choose(.full)
            await settle { model.notice != nil }
            #expect(model.headline.title == title && model.preset == .system && bench.closes == 1 && model.states.isEmpty)
        }
        let silent = Bench(), (model, _) = model(silent)
        silent.answer(nil)
        model.choose(.cool)
        await settle { model.notice != nil }
        #expect(model.headline.title == "The helper did not answer." && model.preset == .system)
    }

    @Test func whenTheHelperTakesTheFansBackTheAppSaysWhy() async {
        let bench = Bench(), (model, _) = model(bench)
        model.choose(.full)
        await settle { model.preset == .full }

        // It got too hot: the helper gave the fans back and hung up.
        bench.answer(nil, afterwards: FanReport(state: .tooHot, hottest: 96))
        bench.drop()
        await settle { model.notice != nil }
        #expect(model.preset == .system && model.states.isEmpty && model.headline.title == "Too hot. macOS has the fans.")
        #expect(bench.calls.last == .report)

        // The helper died: nothing left to ask, and still the truth on screen.
        let other = Bench(), (next, _) = self.model(other)
        next.choose(.full)
        await settle { next.preset == .full }
        other.answer(nil, afterwards: nil)
        other.drop()
        await settle { next.notice != nil }
        #expect(next.preset == .system && next.headline.title == "macOS has the fans again.")

        // A line that was closed on purpose reports nothing afterwards.
        let quiet = Bench(), (last, _) = self.model(quiet)
        last.choose(.full)
        await settle { last.preset == .full }
        last.choose(.system)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(last.notice == nil)
    }

    @Test func speedsAreOnlyReadWhileTheyCanBeSeenAndStoppingLetsGo() async {
        let bench = Bench(), (model, context) = model(bench)
        model.start()
        #expect(!pulse.isRunning)
        context.watch(true)
        model.attention(true)
        await settle { !model.fans.isEmpty }
        #expect(pulse.period == 2 && model.fans.count == 2 && model.heat == 61 && context.notes == ["Reads fan speeds every 2 s"])
        context.watch(false)
        #expect(!pulse.isRunning)

        model.choose(.full)
        await settle { model.preset == .full }
        // Held fans cost the app nothing: no clock runs for them.
        #expect(!pulse.isRunning)
        model.stop()
        context.revoke()
        #expect(bench.closes == 1 && model.preset == .system && context.isClear)
    }

    @Test func thePaletteOffersWhatIsNotOn() async throws {
        let bench = Bench(), (model, _) = model(bench)
        #expect(model.commands(matching: "").map(\.title) == ["Fans: cool", "Fans: full"])
        try #require(model.commands(matching: "").last).run()
        await settle { model.preset == .full }
        #expect(model.commands(matching: "").map(\.title) == ["Fans: back to macOS", "Fans: cool"])
        #expect(model.plan(for: .system) == nil && model.plan(for: .full) == .level(1) && FanPreset.coolCurve.isValid)
    }
}
