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
    private var isForced = false
    var hasHelper = true

    var calls: [FansCall] { lock.withLock { asked } }
    /// What the helper was asked to do, without the questions after how it stands.
    var plans: [FanPlan] { calls.compactMap { if case .hold(let plan) = $0 { plan } else { nil } } }
    var closes: Int { lock.withLock { closed } }
    var isConnected: Bool { lock.withLock { loss != nil } }

    /// - Parameter afterwards: What a question over a line of its own is answered with.
    func answer(_ report: FanReport?, afterwards: FanReport? = FanReport(state: .system)) {
        lock.withLock {
            reply = report
            later = afterwards
        }
    }

    /// The fans are in somebody's hands, as the controller shows it to anyone.
    func force(_ isForced: Bool) {
        lock.withLock { self.isForced = isForced }
    }

    /// The helper hangs up, as it does when it takes the fans back.
    func drop() {
        lock.withLock { let loss = self.loss; self.loss = nil; return loss }?()
    }

    var world: FansModel.World {
        FansModel.World(read: {
            let isForced = self.lock.withLock { self.isForced }
            return ([Fan(speed: 1800, minimum: 1200, maximum: 5779, isHeld: isForced), Fan(speed: 1750, minimum: 1200, maximum: 6241, isHeld: isForced)], 61)
        }, connect: { onLoss in
            guard self.hasHelper else { return nil }
            self.lock.withLock { self.loss = onLoss }
            return HelperLine(send: { call in self.lock.withLock { self.asked.append(call); return self.reply } },
                              close: { self.lock.withLock { self.closed += 1; self.loss = nil } })
        }, ask: { call in self.lock.withLock { self.asked.append(call); return self.later } })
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
        #expect(bench.plans == [.level(1)] && model.report?.targets == [5779, 6241] && bench.isConnected)
        #expect(model.states.map(\.title) == ["Fans: Full"] && model.headline.title == "The fans give everything.")

        // Another preset goes over the same line.
        model.choose(.cool)
        await settle { model.preset == .cool }
        model.choose(.quiet)
        await settle { model.preset == .quiet }
        #expect(bench.plans == [.level(1), .cool, .level(0)] && bench.closes == 0 && model.headline.title == "The fans keep quiet.")

        // Back to macOS takes no call at all: the helper lets go when the line ends.
        model.states[0].end()
        #expect(model.preset == .system && bench.closes == 1 && !bench.isConnected && model.report == nil)
        #expect(bench.plans.count == 3 && !bench.calls.contains(.release))
    }

    @Test func theOwnCurveIsRememberedAndFollowedOnceTheHandLetsGo() async {
        let bench = Bench(), (model, _) = model(bench, isLive: true)
        model.shape { $0.setLevel(0.36) }
        model.keepShape()
        #expect(bench.calls.isEmpty, "a curve alone takes no fans")
        model.choose(.own)
        await settle { model.preset == .own }
        model.shape { $0.setStart(70) }
        #expect(bench.plans.count == 1, "nothing is sent while the hand is on it")
        model.shape { $0.setFull(80) }
        model.keepShape()
        await settle { bench.plans.count == 2 }
        #expect(bench.plans == [.curve([.init(heat: 60, share: 0.35), .init(heat: 90, share: 1)]), .curve([.init(heat: 70, share: 0.35), .init(heat: 80, share: 1)])])
        #expect(model.headline.title == "The fans follow your curve.")

        // The curve survives a restart; the preset deliberately does not.
        let (next, _) = self.model(Bench(), isLive: true)
        #expect(next.curve == FanCurve(level: 0.35, start: 70, full: 80) && next.preset == .system)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aCurveCannotBeBentIntoOneThatIsRefused() throws {
        var curve = FanCurve()
        #expect(curve.plan == .curve([.init(heat: 60, share: 0.2), .init(heat: 90, share: 1)]) && curve.plan.isValid)
        // The two temperatures push each other along and stop at the edges.
        curve.setStart(88)
        #expect(curve.start == 88 && curve.full == 93)
        curve.setStart(200)
        #expect(curve.start == 90 && curve.full == 95 && curve.plan.isValid)
        curve.setFull(0)
        #expect(curve.start == 35 && curve.full == 40 && curve.plan.isValid)
        curve.setLevel(7)
        #expect(curve.level == 1 && curve.plan.isValid)
        curve.setLevel(-1)
        #expect(curve.level == 0 && curve.plan.isValid)

        // Files: from before there were curves, bent by hand, and empty.
        func read(_ text: String) throws -> FanCurve { try JSONDecoder().decode(FanCurve.self, from: Data(text.utf8)) }
        #expect(try read(#"{"level": 0.7}"#) == FanCurve(level: 0.7, start: 60, full: 90))
        #expect(try read(#"{"level": 1}"#) == FanCurve(), "a fixed full speed is a preset now, and no curve")
        #expect(try read(#"{"level": 1, "start": 40, "full": 50}"#) == FanCurve(level: 1, start: 40, full: 50))
        #expect(try read(#"{"level": -3, "start": 99, "full": 12}"#).plan.isValid)
        #expect(try read("{}") == FanCurve())
    }

    @Test func theHeadlineSaysWhoSetsThePace() async {
        let bench = Bench(), (model, _) = model(bench)
        bench.answer(FanReport(state: .held, targets: [2574, 2712], isGuarding: true, hottest: 88))
        model.choose(.quiet)
        await settle { model.preset == .quiet }
        #expect(model.headline.title == "The heat sets the pace." && model.headline.detail?.contains("Quiet") == true && !model.headline.isAlert)
        // It cooled down: the next look over the line says so.
        bench.answer(FanReport(state: .held, targets: [1200, 1200], hottest: 70))
        model.attention(true)
        await settle { model.report?.isGuarding == false }
        #expect(model.headline.title == "The fans keep quiet." && bench.closes == 0)
        // Full speed is full speed: there is nothing the guard could add.
        bench.answer(FanReport(state: .held, targets: [5779, 6241], isGuarding: true, hottest: 96))
        model.choose(.full)
        await settle { model.preset == .full }
        #expect(model.headline.title == "The fans give everything.")
    }

    @Test func fansInSomebodyElsesHandsAreNotCalledMacOSs() async {
        let bench = Bench(), (model, _) = model(bench)
        model.attention(true)
        await settle { !model.fans.isEmpty }
        #expect(model.holder == nil && bench.calls.isEmpty, "nothing to ask while macOS has them")

        // Another part of Forcequitter: the helper knows.
        bench.force(true)
        bench.answer(nil, afterwards: FanReport(state: .held, targets: [3000, 3200]))
        model.attention(true)
        await settle { model.holder == .boost }
        #expect(model.headline.title == "The boost has the fans." && model.states.isEmpty)

        // A program that is none of ours: the helper holds nothing.
        bench.answer(nil, afterwards: FanReport(state: .system))
        model.attention(true)
        await settle { model.holder == .stranger }
        #expect(model.headline.title == "Another app has the fans.")

        bench.force(false)
        model.attention(true)
        await settle { model.holder == nil }
        #expect(model.headline.title == "macOS runs the fans.")

        // Without root access there is nobody to ask, and no boost that could hold them.
        let locked = Bench(), (other, _) = self.model(locked, root: .off)
        locked.force(true)
        other.attention(true)
        await settle { other.holder != nil }
        #expect(other.holder == .stranger && locked.calls.isEmpty)
    }

    @Test func withoutRootNothingIsAskedAndTheWayInIsOffered() async throws {
        let bench = Bench(), (model, context) = model(bench, root: .off)
        model.choose(.full)
        #expect(model.preset == .system && bench.calls.isEmpty && !bench.isConnected)
        #expect(model.headline.title == "Fans need root access." && model.headline.isAlert)
        // Once it is on, the preset that was asked for follows by itself.
        context.host.onUnlock = { context.host.setRoot(true) }
        try #require(model.headline.offer).run()
        await settle { model.preset == .full }
        #expect(model.preset == .full && bench.plans == [.level(1)])

        let unreachable = Bench()
        unreachable.hasHelper = false
        let (other, _) = self.model(unreachable)
        other.choose(.full)
        #expect(other.headline.title == "The helper is out of reach." && other.preset == .system)
    }

    @Test func aMacThatSaysNoKeepsItsFansAndTheReasonIsShown() async {
        for (state, title) in [(FanReport.State.refused, "This Mac keeps its fans to itself."), (.stuck, "A fan does not follow."), (.noSensors, "No temperature to watch.")] {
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

        // A fan stands still: the helper gave them back and hung up.
        bench.answer(nil, afterwards: FanReport(state: .stuck, hottest: 71, detail: "Fan 2 turns at 0 rpm instead of 6241."))
        bench.drop()
        await settle { model.notice != nil }
        #expect(model.preset == .system && model.states.isEmpty && model.headline.title == "A fan does not follow.")
        #expect(model.headline.detail == "Fan 2 turns at 0 rpm instead of 6241. macOS has them again." && bench.calls.last == .report)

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

    @Test func anAnswerThatComesAfterLettingGoChangesNothing() async {
        let bench = Bench(), (model, _) = model(bench)
        model.choose(.full)
        model.stop()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(model.preset == .system && model.report == nil && model.notice == nil && !bench.isConnected)
        // And the next wish is heard.
        model.choose(.cool)
        await settle { model.preset == .cool }
        #expect(model.preset == .cool && bench.isConnected)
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
        #expect(model.commands(matching: "").map(\.title) == ["Fans: quiet", "Fans: cool", "Fans: full", "Fans: own curve"])
        try #require(model.commands(matching: "").first { $0.title == "Fans: full" }).run()
        await settle { model.preset == .full }
        #expect(model.commands(matching: "").map(\.title) == ["Fans: back to macOS", "Fans: quiet", "Fans: cool", "Fans: own curve"])
        #expect(model.plan(for: .system) == nil && FanPreset.allCases.compactMap(model.plan).allSatisfy(\.isValid))
    }
}
