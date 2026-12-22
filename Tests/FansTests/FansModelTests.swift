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
    private var isPaused = false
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

    /// The helper takes its time: what it is asked stays without an answer until it goes on.
    func pause(_ isPaused: Bool) {
        lock.withLock { self.isPaused = isPaused }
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
            return HelperLine(send: { call in
                self.lock.withLock { self.asked.append(call) }
                while self.lock.withLock({ self.isPaused }) { try? await Task.sleep(for: .milliseconds(2)) }
                return self.lock.withLock { self.reply }
            },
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

    @Test func aSliderTakesTheFansOverOnceTheHandLetsGo() async {
        let bench = Bench(), (model, _) = model(bench, isLive: true)
        model.attention(true)
        await settle { !model.fans.isEmpty }
        // While macOS has the fans, the sliders stand where the fans are.
        #expect(model.fans.count == 2 && abs(model.position(of: 0) - 0.131) < 0.001 && abs(model.position(of: 1) - 0.109) < 0.001)
        #expect(model.shownPlan == nil && model.target(of: 0) == nil)

        // The one that is moved moves in steps of 50 rpm, the other stays as fast as it is.
        model.move(0, to: 0.7)
        #expect(model.isShaping && model.target(of: 0) == 4400 && model.target(of: 1) == 1750 && bench.calls.isEmpty, "nothing is sent while the hand is on it")
        #expect(model.shownPlan == model.own.plan && model.preset == .system)
        model.move(0, to: 0.5)
        model.letGo()
        await settle { model.preset == .own }
        #expect(bench.plans == [model.own.plan] && !model.isShaping && model.own.shares.count == 2)
        #expect(abs(model.own[0] - 2300 / 4579) < 0.0001 && abs(model.own[1] - 550 / 5041) < 0.0001)
        #expect(model.headline.title == "The fans turn as you set them." && model.states.map(\.title) == ["Fans: Manual"])

        // Then the other one alone, all the way to the end.
        model.move(1, to: 1)
        model.letGo()
        await settle { bench.plans.count == 2 }
        #expect(abs(model.own[0] - 2300 / 4579) < 0.0001 && model.own[1] == 1 && bench.plans.last == model.own.plan)

        // The speeds survive a restart; that they are in use deliberately does not.
        let (next, _) = self.model(Bench(), isLive: true)
        #expect(next.own == model.own && next.preset == .system)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aWishThatComesWhileTheHelperIsBusyIsNotLost() async {
        let bench = Bench(), (model, _) = model(bench)
        model.attention(true)
        await settle { !model.fans.isEmpty }
        bench.pause(true)
        model.move(0, to: 0.3)
        model.letGo()
        await settle { bench.plans.count == 1 }
        // The hand goes on before the helper has answered, and is still there when it does.
        model.move(0, to: 0.6)
        bench.pause(false)
        await settle { model.preset == .own }
        #expect(model.isShaping && bench.plans.count == 1)
        model.letGo()
        await settle { bench.plans.count == 2 && !model.isShaping }
        #expect(bench.plans.last == model.own.plan && abs(model.own[0] - 0.6) < 0.01 && !model.isShaping)

        // Several wishes in a row: the last one counts.
        bench.pause(true)
        model.choose(.quiet)
        await settle { bench.plans.count == 3 }
        model.choose(.cool)
        model.choose(.full)
        bench.pause(false)
        await settle { model.preset == .full }
        #expect(Array(bench.plans.suffix(2)) == [.level(0), .level(1)] && model.preset == .full)
    }

    @Test func aSliderLeftBehindCountsAndWithoutRootItGoesBack() async throws {
        let bench = Bench(), (model, _) = model(bench)
        model.attention(true)
        await settle { !model.fans.isEmpty }
        // The panel closes under the hand.
        model.move(1, to: 0.8)
        model.attention(false)
        await settle { model.preset == .own }
        #expect(bench.plans == [model.own.plan])
        // Letting go of nothing asks for nothing.
        model.letGo()
        #expect(bench.plans.count == 1)
        // A preset ends what a hand began.
        model.move(1, to: 0.2)
        model.choose(.cool)
        #expect(!model.isShaping)

        let locked = Bench(), (other, context) = self.model(locked, root: .off)
        other.attention(true)
        await settle { !other.fans.isEmpty }
        let before = other.position(of: 0)
        other.move(0, to: 0.9)
        #expect(other.position(of: 0) > 0.89)
        other.letGo()
        #expect(other.headline.title == "Fans need root access." && other.position(of: 0) == before && locked.calls.isEmpty)
        // Once it is on, the speed that was asked for follows by itself.
        context.host.onUnlock = { context.host.setRoot(true) }
        try #require(other.headline.offer).run()
        await settle { other.preset == .own }
        #expect(other.position(of: 0) > 0.89 && locked.plans == [other.own.plan])
    }

    @Test func whateverTheFileSaysTheSpeedsCanBeUsed() throws {
        var speeds = FanSpeeds()
        #expect(speeds.plan == .levels([0.4]) && speeds[0] == 0.4 && speeds[5] == 0.4)
        // Setting one leaves the others where they were.
        speeds[2] = 0.9
        #expect(speeds.shares == [0.4, 0.4, 0.9] && speeds[3] == 0.9)
        speeds[0] = 7
        speeds[1] = -1
        speeds[50] = 0.5
        #expect(speeds.shares == [1, 0, 0.9] && speeds.plan.isValid)

        func read(_ text: String) throws -> FanSpeeds { try JSONDecoder().decode(FanSpeeds.self, from: Data(text.utf8)) }
        #expect(try read(#"{"shares": [0.25, 0.5]}"#).shares == [0.25, 0.5])
        #expect(try read(#"{"level": 0.7, "start": 64, "full": 95}"#).shares == [0.7], "from when all fans followed one curve")
        #expect(try read(#"{"shares": []}"#) == FanSpeeds() && read("{}") == FanSpeeds())
        #expect(try read(#"{"shares": [-3, 9, 1, 1, 1, 1, 1, 1, 1, 1]}"#).plan == .levels([0, 1, 1, 1, 1, 1, 1, 1]))
        #expect(try read(#"{"shares": [-3, 9, 1, 1, 1, 1, 1, 1, 1, 1]}"#).plan.isValid)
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
        #expect(model.commands(matching: "").map(\.title) == ["Fans: quiet", "Fans: cool", "Fans: full", "Fans: the speeds you set"])
        try #require(model.commands(matching: "").first { $0.title == "Fans: full" }).run()
        await settle { model.preset == .full }
        #expect(model.commands(matching: "").map(\.title) == ["Fans: back to macOS", "Fans: quiet", "Fans: cool", "Fans: the speeds you set"])
        #expect(model.plan(for: .system) == nil && FanPreset.allCases.compactMap(model.plan).allSatisfy(\.isValid))
    }

    @Test func aSpeedCanBeTyped() async throws {
        let bench = Bench(), (model, _) = model(bench)
        let answer = try #require(model.commands(matching: "fans 40 %").first)
        #expect(answer.isAnswer && answer.title == "Set the fans to 40 %" && model.example == "fans 40")
        answer.run()
        await settle { model.preset == .own }
        #expect(bench.plans == [.levels([0.4])] && model.position(of: 0) == 0.4 && model.position(of: 1) == 0.4)
        #expect(!model.commands(matching: "fans 140").contains(where: \.isAnswer) && !model.commands(matching: "40").contains(where: \.isAnswer))
        #expect(self.model(Bench(), root: .off).0.example == nil)
    }
}
