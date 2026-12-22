import ForcequitterKit
import Foundation
import Hardware
import TestSupport
import Testing
@testable import FansCore

/// A Mac with two fans and two temperature sensors, the way Apple silicon reports them.
private func mac(heat: Float = 60, unlock: Bool = false) -> FakeSensors {
    var keys: [String: SensorValue] = [
        "FNum": SensorValue(type: "ui8 ", bytes: [2]),
        "Tp01": FakeSensors.float(heat), "Tg0f": FakeSensors.float(heat - 10),
    ]
    for (index, top) in [Float(5779), 6241].enumerated() {
        keys["F\(index)Md"] = SensorValue(type: "ui8 ", bytes: [0])
        keys["F\(index)Tg"] = FakeSensors.float(0)
        keys["F\(index)Mn"] = FakeSensors.float(1200)
        keys["F\(index)Mx"] = FakeSensors.float(top)
        keys["F\(index)Ac"] = FakeSensors.float(0)
    }
    if unlock { keys["Ftst"] = SensorValue(type: "ui8 ", bytes: [0]) }
    let bus = FakeSensors(keys)
    bus.echo = ["F0Tg": "F0Ac", "F1Tg": "F1Ac"]
    return bus
}

private func heat(_ bus: FakeSensors, _ degrees: Float) {
    bus.set("Tp01", FakeSensors.float(degrees))
    bus.set("Tg0f", FakeSensors.float(degrees - 10))
}

private extension FanControl {
    @discardableResult
    func hold(_ plan: FanPlan) -> FanReport { hold([plan]) }

    /// Several looks in a row, two seconds apart in real life.
    @discardableResult
    func tick(_ times: Int) -> FanReport { (1..<times).reduce(tick()) { _, _ in tick() } }
}

private func hex(_ speed: Float) -> String {
    withUnsafeBytes(of: speed) { $0.map { String(format: "%02x", $0) }.joined() }
}

struct FanControlTests {
    @Test func fullSpeedIsEveryFansOwnMaximum() {
        let bus = mac(), control = FanControl(bus: bus)
        #expect(control.report() == FanReport(state: .system, hottest: 60) && bus.writes.isEmpty)
        #expect(control.hold(.level(1)) == FanReport(state: .held, targets: [5779, 6241], hottest: 60))
        #expect(bus.writes == ["F0Md=01", "F1Md=01", "F0Tg=\(hex(5779))", "F1Tg=\(hex(6241))"])
        // A share is a share of each fan's own range.
        #expect(control.hold(.level(0.5)).targets == [3490, 3721])
        #expect(control.hold(.level(0)).targets == [1200, 1200])

        bus.clearWrites()
        #expect(control.release() == FanReport(state: .system, hottest: 60))
        #expect(bus.writes == ["F0Md=00", "F1Md=00"] && !control.isHeld)
        // Giving back what is not held writes nothing.
        bus.clearWrites()
        control.release()
        #expect(bus.writes.isEmpty)
    }

    @Test func atTheLimitTheFansGiveEverythingWhateverThePlanSays() {
        let bus = mac(), control = FanControl(bus: bus)
        #expect(control.hold(.level(0)).targets == [1200, 1200])
        heat(bus, 95)
        #expect(control.tick() == FanReport(state: .held, targets: [5779, 6241], isGuarding: true, hottest: 95), "at once, not evened out")
        // The graphics processor counts as much as the processor.
        control.release()
        heat(bus, 60)
        control.hold(.level(0.2))
        bus.set("Tg0f", FakeSensors.float(97))
        #expect(control.tick().targets == [5779, 6241])
        // Taking over while it is that hot can only help, and starts at full speed.
        control.release()
        #expect(control.hold(.level(0)).targets == [5779, 6241])
        // Who asked for everything anyway is not being overruled.
        #expect(!control.hold(.level(1)).isGuarding)
    }

    @Test func fromEightyFiveDegreesTheHeatSetsAFloorUnderEveryPlan() {
        #expect(FanControl.floor(at: 60) == 0 && FanControl.floor(at: 85) == 0)
        #expect(FanControl.floor(at: 90) == 0.5 && FanControl.floor(at: 95) == 1 && FanControl.floor(at: 120) == 1)

        let bus = mac(), control = FanControl(bus: bus)
        // The user asked for the slowest the fans can turn, and gets it for as long as it is safe.
        #expect(control.hold(.level(0)).targets == [1200, 1200])
        heat(bus, 84)
        #expect(control.tick(60) == FanReport(state: .held, targets: [1200, 1200], hottest: 84))
        heat(bus, 90)
        let warm = control.tick(60)
        #expect(warm.isGuarding && warm.targets.allSatisfy { (3300...3750).contains($0) })
        // A plan that asks for more than the floor is simply followed.
        let busy = control.hold(.level(0.8))
        #expect(!busy.isGuarding && busy.targets == [4863, 5233])
    }

    @Test func theFansDoNotHuntWhenACoreFlaresUp() {
        let bus = mac(heat: 60), control = FanControl(bus: bus)
        control.hold(.cool)
        let calm = control.tick(5).targets[0]
        // One core jumps by 25 degrees for two seconds, which is every other second in real life.
        heat(bus, 85)
        let flare = control.tick().targets[0]
        heat(bus, 60)
        #expect(flare - calm < 900, "a quarter of the way at most")
        #expect(FanPlan.cool.share(at: 85) * 4579 + 1200 - calm > 2000, "where it would have gone without evening out")
        // Heat that stays is followed all the way, and within a quarter of a minute most of it.
        heat(bus, 80)
        #expect(control.tick(8).targets[0] > 4200)
        #expect(control.tick(20).targets[0] > 4500)
        // Cooling down takes its time, so the sound does not rise and fall with every page load.
        let before = control.report().targets[0]
        heat(bus, 60)
        #expect(control.tick(3).targets[0] > before - 700)
        #expect(control.tick(80).targets[0] < 2900)
    }

    @Test func everyFanCanHaveASpeedOfItsOwn() {
        let bus = mac(heat: 60), control = FanControl(bus: bus)
        #expect(control.hold(.levels([0.5, 0])).targets == [3490, 1200])
        #expect(control.hold(.levels([0.5, 1])).targets == [3490, 6241] && bus.writes.suffix(2) == ["F0Tg=\(hex(3490))", "F1Tg=\(hex(6241))"])
        // A fan nobody spoke of goes by the last one that was.
        #expect(control.hold(.levels([0.5])).targets == [3490, 3721])

        // The guard looks after each: the slow one gets more air, the fast one keeps what it has.
        control.hold(.levels([0, 0.9]))
        heat(bus, 90)
        let warm = control.tick(60)
        #expect(warm.isGuarding && (3300...3750).contains(warm.targets[0]) && warm.targets[1] == 5737)
        heat(bus, 96)
        #expect(control.tick(60).targets == [5779, 6241])
    }

    @Test func whoWantsTheMostAirWins() {
        let bus = mac(heat: 60), control = FanControl(bus: bus)
        #expect(control.hold([.level(0), .level(0.5)]).targets == [3490, 3721])
        #expect(control.hold([.level(0.5), .cool]).targets == [3490, 3721])
        // For every fan by itself.
        #expect(control.hold([.levels([1, 0]), .level(0.5)]).targets == [5779, 3721])
        #expect(control.hold([]).state == .refused && !control.isHeld)
    }

    @Test func aFanThatDoesNotTurnAsToldEndsItAndSaysWhich() {
        let bus = mac(), control = FanControl(bus: bus)
        control.hold(.level(1))
        #expect(control.tick(20).state == .held)
        // Blocked: the target is taken, and the blades stand still.
        bus.echo = [:]
        bus.set("F1Ac", FakeSensors.float(0))
        #expect(control.tick(7).state == .held, "a fan has time to come up to its speed")
        let report = control.tick()
        #expect(report.state == .stuck && report.detail == "Fan 2 turns at 0 rpm instead of 6241." && !control.isHeld)
        #expect(bus.number("F0Md") == 0 && bus.number("F1Md") == 0)

        // A fan that only stumbled is not blamed for it later.
        let other = mac(), patient = FanControl(bus: other)
        patient.hold(.level(1))
        for _ in 0..<5 {
            other.set("F0Ac", FakeSensors.float(900))
            #expect(patient.tick(7).state == .held)
            other.set("F0Ac", FakeSensors.float(5700))
            #expect(patient.tick().state == .held)
        }
        // One that does not tell its speed cannot be judged.
        let silent = mac(), trusting = FanControl(bus: silent)
        silent.echo = [:]
        for key in ["F0Ac", "F1Ac"] { silent.set(key, SensorValue(type: "hex_", bytes: [0, 0])) }
        trusting.hold(.level(1))
        #expect(trusting.tick(20).state == .held)
    }

    @Test func withoutATemperatureTheFansAreNotTouched() {
        // A Mac that names its sensors in a way we do not know.
        let bus = mac()
        bus.set("Tp01", SensorValue(type: "hex_", bytes: [0, 0]))
        bus.set("Tg0f", SensorValue(type: "hex_", bytes: [0, 0]))
        let blind = FanControl(bus: bus)
        #expect(blind.hold(.level(1)) == FanReport(state: .noSensors) && bus.writes.isEmpty)

        // Sensors that stop answering while the fans are held: straight back to macOS.
        let other = mac(), control = FanControl(bus: other)
        control.hold(.level(0.3))
        heat(other, 0)
        other.clearWrites()
        #expect(control.tick().state == .noSensors && other.writes == ["F0Md=00", "F1Md=00"])
    }

    @Test func aMacThatDoesNotTakeAValueKeepsItsFans() {
        // Not root, or a firmware that guards the key: the write is refused.
        let locked = mac()
        locked.locked = ["F1Md"]
        let control = FanControl(bus: locked)
        #expect(control.hold(.level(1)).state == .refused && !control.isHeld)
        // The fan that was already taken is given back.
        #expect(locked.writes == ["F0Md=01", "F0Md=00"])

        // A key that says yes and keeps its value: caught by reading it back.
        let deaf = mac()
        deaf.deaf = ["F0Tg"]
        #expect(FanControl(bus: deaf).hold(.level(1)).state == .refused)
        #expect(deaf.number("F0Md") == 0 && deaf.number("F1Md") == 0)

        // A fan without a usable range, or a Mac without fans, is never touched.
        let odd = mac()
        odd.set("F1Mx", FakeSensors.float(900))
        #expect(FanControl(bus: odd).hold(.level(1)).state == .refused && odd.writes.isEmpty)
        let fanless = FakeSensors(["Tp01": FakeSensors.float(50)])
        #expect(FanControl(bus: fanless).hold(.level(1)).state == .refused && fanless.writes.isEmpty)
    }

    @Test func whereMacOSHasToLetGoFirstItIsAskedAndGivenTime() {
        let bus = mac(unlock: true)
        bus.slow = ["F0Md": 4]
        var pauses = 0
        let control = FanControl(bus: bus) { _ in pauses += 1 }
        #expect(control.hold(.level(1)).state == .held && pauses == 4)
        #expect(bus.writes.first == "Ftst=01")
        bus.clearWrites()
        control.release()
        #expect(bus.writes == ["F0Md=00", "F1Md=00", "Ftst=00"])

        // macOS never lets go: the attempts end, and the switch is put back.
        let stubborn = mac(unlock: true)
        stubborn.locked = ["F0Md"]
        pauses = 0
        let other = FanControl(bus: stubborn) { _ in pauses += 1 }
        #expect(other.hold(.level(1)).state == .refused && pauses == 29)
        #expect(stubborn.writes == ["Ftst=01", "Ftst=00"])
    }

    @Test func aControllerThatCarriesAWriteOutAMomentLaterIsGivenThatMoment() {
        // What an M1 Pro does: the write is taken at once and shows a quarter of a second later.
        let bus = mac()
        bus.lag = 4
        var pauses = 0
        let control = FanControl(bus: bus) { _ in pauses += 1 }
        #expect(control.hold(.level(1)) == FanReport(state: .held, targets: [5779, 6241], hottest: 60))
        #expect(pauses > 0 && pauses <= 4 * 4, "waited, and not longer than it took")
        #expect(bus.writes == ["F0Md=01", "F1Md=01", "F0Tg=\(hex(5779))", "F1Tg=\(hex(6241))"], "nothing is written twice while waiting")
        control.release()
        #expect(bus.number("F0Md") == 0 && bus.number("F1Md") == 0)

        // A value that never shows is a refusal, after a second and with the reason.
        let deaf = mac()
        deaf.deaf = ["F0Md"]
        pauses = 0
        let report = FanControl(bus: deaf) { _ in pauses += 1 }.hold(.level(1))
        #expect(report.state == .refused && pauses == 20 && report.detail == "fan 1, manual mode: taken, but still reads back 0 a second later")
    }

    @Test func aCurveIsStraightLinesBetweenItsPoints() {
        let plan = FanPlan.curve([.init(heat: 50, share: 0.2), .init(heat: 70, share: 0.6), .init(heat: 90, share: 1)])
        #expect(plan.share(at: 30) == 0.2 && plan.share(at: 50) == 0.2 && plan.share(at: 60) == 0.4)
        #expect(plan.share(at: 70) == 0.6 && plan.share(at: 80) == 0.8 && plan.share(at: 99) == 1)
        #expect(FanPlan.cool.isValid && FanPlan.cool.share(at: 40) == 0.15 && FanPlan.cool.share(at: 90) == 1)

        // The first speed goes by the heat as it is. A change too small to hear is not written.
        let bus = mac(heat: 60), control = FanControl(bus: bus)
        #expect(control.hold(plan).targets == [3032, 3216])
        bus.clearWrites()
        heat(bus, 61)
        #expect(control.tick(20).targets == [3032, 3216] && bus.writes.isEmpty)
    }

    @Test func afterSleepTheFansAreTakenAgain() {
        let bus = mac(), control = FanControl(bus: bus)
        control.hold(.level(0.5))
        // The controller started over: both fans are back in macOS's hands.
        bus.set("F0Md", SensorValue(type: "ui8 ", bytes: [0]))
        bus.set("F1Md", SensorValue(type: "ui8 ", bytes: [0]))
        bus.clearWrites()
        #expect(control.tick().state == .held)
        #expect(bus.writes == ["F0Md=01", "F1Md=01", "F0Tg=\(hex(3490))", "F1Tg=\(hex(3721))"])
        // And if macOS does not hand them over again, they stay with macOS.
        bus.set("F0Md", SensorValue(type: "ui8 ", bytes: [0]))
        bus.locked = ["F0Md"]
        #expect(control.tick().state == .refused && !control.isHeld)
    }

    @Test func onlySanePlansAreCarriedOut() {
        for share in [-0.1, 1.01, .nan, .infinity] { #expect(!FanPlan.level(share).isValid) }
        #expect(FanPlan.level(0).isValid && FanPlan.level(1).isValid)
        #expect(FanPlan.levels([0]).isValid && FanPlan.levels([0, 0.5, 1]).isValid)
        for shares in [[], [0.5, 1.01], [.nan], [-0.1, 0.5], [Double](repeating: 0.5, count: 9)] { #expect(!FanPlan.levels(shares).isValid) }
        func curve(_ points: [(Double, Double)]) -> FanPlan { .curve(points.map { .init(heat: $0.0, share: $0.1) }) }
        #expect(curve([(40, 0), (90, 1)]).isValid)
        #expect(!curve([(40, 0)]).isValid, "one point is no curve")
        #expect(!curve((0..<9).map { (Double(30 + $0 * 5), 0.1) }).isValid, "too many points")
        #expect(!curve([(60, 0.5), (50, 0.8)]).isValid, "the heat has to rise")
        #expect(!curve([(50, 0.8), (60, 0.5)]).isValid, "a hotter Mac never gets less air")
        #expect(!curve([(10, 0), (60, 1)]).isValid && !curve([(40, 0), (60, 1.5)]).isValid && !curve([(40, .nan), (60, 1)]).isValid)
        let bus = mac()
        #expect(FanControl(bus: bus).hold(.level(2)).state == .refused && bus.writes.isEmpty)
    }

    @Test func speedsAreWrittenInTheEncodingTheFanUses() {
        #expect(SensorValue.encode(1200, as: "flt ") == [0x00, 0x00, 0x96, 0x44])
        #expect(SensorValue.encode(1200, as: "fpe2") == [0x12, 0xC0])
        #expect(SensorValue.encode(1, as: "ui8 ") == [1])
        #expect(SensorValue.encode(1200, as: "sp78") == nil && SensorValue.encode(-1, as: "fpe2") == nil && SensorValue.encode(300, as: "ui8 ") == nil)
        // An older Mac: fixed-point speeds.
        let bus = mac()
        for key in ["F0Tg", "F1Tg"] { bus.set(key, SensorValue(type: "fpe2", bytes: [0, 0])) }
        #expect(FanControl(bus: bus).hold(.level(0)).targets == [1200, 1200])
        #expect(bus.writes.suffix(2) == ["F0Tg=12c0", "F1Tg=12c0"])
    }
}

@Suite(.serialized)
struct FanKeeperTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let queue = DispatchQueue(label: "test.helper")

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private var marker: String { directory.appending(path: "\(Identity.helper).fans").path }

    private func settle(_ condition: @escaping () -> Bool) async {
        for _ in 0..<400 where !queue.sync(execute: condition) { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theFansAreHeldForAsLongAsTheAppStaysConnected() {
        let bus = mac(), keeper = FanKeeper(bus: bus, queue: queue, every: 60, directory: directory), peer = Peer()
        queue.sync {
            #expect(keeper.answer(.hold(.level(1)), from: peer)?.state == .held)
            #expect(Lease.active == 1 && FileManager.default.fileExists(atPath: marker))
            // A new plan from the same app changes the speed and keeps the one lease.
            #expect(keeper.answer(.hold(.level(0.5)), from: peer)?.targets == [3490, 3721] && Lease.active == 1)
            #expect(keeper.answer(.report, from: peer)?.state == .held)
            // The app is gone, however that happened.
            peer.end()
            #expect(Lease.active == 0 && !FileManager.default.fileExists(atPath: marker))
            #expect(bus.number("F0Md") == 0 && bus.number("F1Md") == 0)
            #expect(keeper.answer(.report, from: Peer())?.state == .system)
        }
    }

    @Test func lettingGoAndPlansThatMakeNoSenseEndTheLease() {
        let bus = mac(), keeper = FanKeeper(bus: bus, queue: queue, every: 60, directory: directory), peer = Peer()
        queue.sync {
            #expect(keeper.answer(.hold(.level(7)), from: peer) == nil && bus.writes.isEmpty && Lease.active == 0)
            _ = keeper.answer(.hold(.level(1)), from: peer)
            #expect(keeper.answer(.release, from: peer)?.state == .system && Lease.active == 0 && bus.number("F0Md") == 0)
            // Letting go of nothing is fine, and leaves fans alone that another program holds.
            bus.set("F0Md", SensorValue(type: "ui8 ", bytes: [1]))
            bus.clearWrites()
            #expect(keeper.answer(.release, from: peer)?.state == .system && bus.writes.isEmpty)
        }
        // A Mac without a controller answers, and refuses.
        #expect(FanKeeper(bus: nil, queue: queue, directory: directory).answer(.hold(.level(1)), from: peer)?.state == .refused)
    }

    @Test func severalHoldTheFansAtOnceAndTheLastOneTurnsOutTheLight() {
        final class Line: @unchecked Sendable { var isCut = false }
        let bus = mac(), keeper = FanKeeper(bus: bus, queue: queue, every: 60, directory: directory)
        let line = Line(), page = Peer { line.isCut = true }, boost = Peer()
        queue.sync {
            // The user wants quiet, a boost wants air: the boost is heard.
            #expect(keeper.answer(.hold(.level(0)), from: page)?.targets == [1200, 1200])
            #expect(keeper.answer(.hold(.level(0.5)), from: boost)?.targets == [3490, 3721])
            #expect(Lease.active == 1)
            // It ends, however that happens, and what the page asked for is back.
            boost.end()
            #expect(keeper.answer(.report, from: page)?.targets == [1200, 1200] && Lease.active == 1 && !line.isCut)
            // The other way round: letting go of one's own plan leaves the other's in force.
            _ = keeper.answer(.hold(.level(0.5)), from: boost)
            #expect(keeper.answer(.release, from: page)?.targets == [3490, 3721])
            #expect(keeper.answer(.release, from: boost)?.state == .system && Lease.active == 0 && bus.number("F0Md") == 0)
        }
    }

    @Test func whenTheFansAreGivenUpEverybodyWhoHeldThemLosesTheLine() async {
        final class Lines: @unchecked Sendable { var cut: Set<String> = [] }
        let bus = mac(), keeper = FanKeeper(bus: bus, queue: queue, every: 0.02, directory: directory), lines = Lines()
        let page = Peer { lines.cut.insert("page") }, boost = Peer { lines.cut.insert("boost") }
        queue.sync {
            _ = keeper.answer(.hold(.level(0.1)), from: page)
            _ = keeper.answer(.hold(.level(0.5)), from: boost)
        }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(queue.sync { Lease.active == 1 && lines.cut.isEmpty }, "looked after, and nothing wrong")
        // Heat alone is no reason to let go: the fans run at full speed.
        heat(bus, 96)
        await settle { bus.number("F0Tg") == 5779 }
        #expect(queue.sync { Lease.active == 1 && lines.cut.isEmpty } && bus.number("F0Md") == 1)
        // Without a temperature nothing can be guarded.
        heat(bus, 0)
        await settle { lines.cut.count == 2 }
        #expect(queue.sync { lines.cut } == ["page", "boost"] && queue.sync { Lease.active } == 0)
        #expect(bus.number("F0Md") == 0 && bus.number("F1Md") == 0)
        #expect(queue.sync { keeper.answer(.report, from: Peer()) }?.state == .noSensors)
    }

    @Test func aRefusalReachesWhoAskedAsAnAnswerAndTheOthersByLosingTheLine() {
        final class Line: @unchecked Sendable { var isCut = false }
        let bus = mac(), keeper = FanKeeper(bus: bus, queue: queue, every: 60, directory: directory)
        let line = Line(), asked = Line(), page = Peer { line.isCut = true }, boost = Peer { asked.isCut = true }
        queue.sync {
            _ = keeper.answer(.hold(.level(0.1)), from: page)
            bus.locked = ["F0Tg"]
            #expect(keeper.answer(.hold(.level(0.9)), from: boost)?.state == .refused)
            #expect(line.isCut && !asked.isCut && Lease.active == 0)
            // Nothing is left behind that a later look could stumble over.
            bus.locked = []
            #expect(keeper.answer(.hold(.level(0)), from: Peer())?.targets == [1200, 1200])
        }
    }

    @Test func aHelperThatDiedHoldingFansIsCleanedUpByTheNextOne() {
        // The marker and two forced fans are all that is left of it.
        let bus = mac()
        bus.set("F0Md", SensorValue(type: "ui8 ", bytes: [1]))
        bus.set("F1Md", SensorValue(type: "ui8 ", bytes: [1]))
        FileManager.default.createFile(atPath: marker, contents: nil)
        FanKeeper(bus: bus, queue: queue, directory: directory).recover()
        #expect(bus.writes == ["F0Md=00", "F1Md=00"] && !FileManager.default.fileExists(atPath: marker))

        // Without a marker, forced fans belong to someone else and stay as they are.
        let other = mac()
        other.set("F0Md", SensorValue(type: "ui8 ", bytes: [1]))
        FanKeeper(bus: other, queue: queue, directory: directory).recover()
        #expect(other.writes.isEmpty)
    }
}
