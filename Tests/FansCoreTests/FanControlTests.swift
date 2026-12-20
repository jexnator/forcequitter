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
    return FakeSensors(keys)
}

private func heat(_ bus: FakeSensors, _ degrees: Float) {
    bus.set("Tp01", FakeSensors.float(degrees))
    bus.set("Tg0f", FakeSensors.float(degrees - 10))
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

    @Test func atTheLimitTheFansGoBackToMacOS() {
        let bus = mac(), control = FanControl(bus: bus)
        control.hold(.level(0.2))
        heat(bus, 94.9)
        #expect(control.tick().state == .held)
        bus.clearWrites()
        heat(bus, 95)
        #expect(control.tick() == FanReport(state: .tooHot, hottest: 95))
        #expect(bus.writes == ["F0Md=00", "F1Md=00"] && !control.isHeld)
        // Nothing is taken over while it is that hot, and nothing is written trying.
        bus.clearWrites()
        #expect(control.hold(.level(1)).state == .tooHot && bus.writes.isEmpty)
        // The graphics processor counts as much as the processor.
        heat(bus, 60)
        control.hold(.level(0.2))
        bus.set("Tg0f", FakeSensors.float(97))
        #expect(control.tick().state == .tooHot)
    }

    @Test func fromEightyDegreesTheHeatSetsAFloorUnderEveryPlan() {
        #expect(FanControl.floor(at: 79) == 0 && FanControl.floor(at: 80) == 0)
        #expect(FanControl.floor(at: 87.5) == 0.5 && FanControl.floor(at: 95) == 1 && FanControl.floor(at: 120) == 1)

        let bus = mac(), control = FanControl(bus: bus)
        // The user asked for the slowest the fans can turn.
        #expect(control.hold(.level(0)).targets == [1200, 1200])
        heat(bus, 87.5)
        #expect(control.tick().targets == [3490, 3721])
        heat(bus, 92)
        #expect(control.tick().targets == [4863, 5233])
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

    @Test func aCurveFollowsTheHeatUpAtOnceAndDownInSteps() {
        let plan = FanPlan.curve([.init(heat: 50, share: 0.2), .init(heat: 70, share: 0.6), .init(heat: 90, share: 1)])
        #expect(plan.share(at: 30) == 0.2 && plan.share(at: 50) == 0.2 && plan.share(at: 60) == 0.4)
        #expect(plan.share(at: 70) == 0.6 && plan.share(at: 80) == 0.8 && plan.share(at: 99) == 1)

        let bus = mac(heat: 60), control = FanControl(bus: bus)
        #expect(control.hold(plan).targets == [3032, 3216])
        heat(bus, 61)
        #expect(control.tick().targets == [3123, 3317], "warmer: faster at once")
        bus.clearWrites()
        heat(bus, 60)
        #expect(control.tick().targets == [3123, 3317] && bus.writes.isEmpty, "a little cooler: no hunting")
        heat(bus, 55)
        #expect(control.tick().targets == [2574, 2712])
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
            // Letting go of nothing is fine, and leaves fans alone that someone else holds.
            bus.set("F0Md", SensorValue(type: "ui8 ", bytes: [1]))
            bus.clearWrites()
            #expect(keeper.answer(.release, from: peer)?.state == .system && bus.writes.isEmpty)
        }
        // A Mac without a controller answers, and refuses.
        #expect(FanKeeper(bus: nil, queue: queue, directory: directory).answer(.hold(.level(1)), from: peer)?.state == .refused)
    }

    @Test func whenItGetsTooHotTheAppLosesTheLine() async {
        final class Line: @unchecked Sendable { var isCut = false }
        let bus = mac(), keeper = FanKeeper(bus: bus, queue: queue, every: 0.02, directory: directory), line = Line()
        let peer = Peer { line.isCut = true }
        queue.sync { _ = keeper.answer(.hold(.level(0.1)), from: peer) }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(queue.sync { Lease.active } == 1 && !line.isCut, "looked after, and nothing wrong")
        heat(bus, 96)
        await settle { line.isCut }
        #expect(line.isCut && queue.sync { Lease.active } == 0 && bus.number("F0Md") == 0 && bus.number("F1Md") == 0)
        #expect(queue.sync { keeper.answer(.report, from: Peer()) }?.state == .tooHot)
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
