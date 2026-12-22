import ForcequitterKit
import Foundation
import Hardware
import IOKit.ps
import TestSupport
import Testing
@testable import BatteryCore

struct BatteryReadingTests {
    @Test func theReadingIsPutTogetherFromWhatMacOSHandsOut() {
        let source: [String: Any] = [kIOPSCurrentCapacityKey: 62, kIOPSIsChargingKey: false, kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
                                     kIOPSTimeToEmptyKey: 192, kIOPSTimeToFullChargeKey: -1]
        let registry: [String: Any] = ["CycleCount": 313, "DesignCycleCount9C": 1000, "Voltage": 12_000, "Amperage": -1150, "AppleRawMaxCapacity": 5000,
                                       "PowerTelemetryData": ["SystemLoad": 13_800, "SystemPowerIn": 0], "AdapterDetails": ["Watts": 96]]
        #expect(Battery.reading(source: source, registry: registry)
            == BatteryReading(charge: 62, minutesLeft: 192, cycles: 313, ratedCycles: 1000, flow: -13.8, load: 13.8, capacity: 60))

        // Charging: the time is the one to full, and the adapter counts.
        let charging: [String: Any] = [kIOPSCurrentCapacityKey: 40, kIOPSIsChargingKey: true, kIOPSPowerSourceStateKey: kIOPSACPowerValue,
                                       kIOPSTimeToEmptyKey: 0, kIOPSTimeToFullChargeKey: 48]
        #expect(Battery.reading(source: charging, registry: ["Voltage": 12_500, "Amperage": 4000, "AdapterDetails": ["Watts": 96], "BatteryData": ["AppleRawMaxCapacity": 4000],
                                                             "PowerTelemetryData": ["SystemLoad": 12_000, "SystemPowerIn": 62_000]])
            == BatteryReading(charge: 40, isCharging: true, isOnAdapter: true, minutesLeft: 48, flow: 50, load: 12, supply: 62, adapterWatts: 96, capacity: 50))

        // Plugged in and held at a limit: no time to tell, and macOS still working it out is none either.
        let held: [String: Any] = [kIOPSCurrentCapacityKey: 85, kIOPSIsChargingKey: false, kIOPSPowerSourceStateKey: kIOPSACPowerValue, kIOPSTimeToEmptyKey: 0]
        #expect(Battery.reading(source: held, registry: [:]) == BatteryReading(charge: 85, isOnAdapter: true))
        let fresh: [String: Any] = [kIOPSCurrentCapacityKey: 85, kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue, kIOPSTimeToEmptyKey: -1]
        #expect(Battery.reading(source: fresh, registry: [:]).minutesLeft == nil)
    }

    @Test func theChargeLimitIsReadFromPowerManagement() {
        let text = """
        Battery level limits:
        (
                {
                Terminated = 0;
                chargeSocLimitDrain = 1;
                chargeSocLimitOwner = 446;
                chargeSocLimitReason = manualChargeLimit;
                chargeSocLimitSoc = 85;
            },
                {
                chargeSocLimitReason = other;
                chargeSocLimitSoc = 90;
            }
        )
        """
        #expect(Battery.limit(in: text) == 85)
        #expect(Battery.limit(in: "No battery level limits set\n") == nil && Battery.limit(in: "") == nil)
        // A limit of 100 is no limit, and nonsense is none either.
        #expect(Battery.limit(in: "chargeSocLimitSoc = 100;") == nil && Battery.limit(in: "chargeSocLimitSoc = abc;") == nil)
    }

    @Test func healthIsReadFromTheSystemProfiler() {
        let report = #"{"SPPowerDataType":[{"_name":"spbattery_information","sppower_battery_health_info":{"sppower_battery_cycle_count":313,"sppower_battery_health":"Good","sppower_battery_health_maximum_capacity":"82%"}},{"_name":"sppower_information"}]}"#
        let health = Battery.health(in: Data(report.utf8))
        #expect(health.percent == 82 && health.condition == "Good")
        let none = Battery.health(in: Data(#"{"SPPowerDataType":[{"_name":"sppower_information"}]}"#.utf8))
        #expect(none.percent == nil && none.condition == nil)
        #expect(Battery.health(in: Data("not json".utf8)).percent == nil)
    }

    @Test func whatItDoesFollowsFromTheReading() {
        #expect(BatteryReading(charge: 62, flow: -12).standing(limit: 80) == .giving)
        #expect(BatteryReading(charge: 40, isCharging: true, isOnAdapter: true, flow: 40, supply: 60).standing(limit: 80) == .charging)
        // Plugged in, and still going down: the adapter gives, and it is not enough.
        #expect(BatteryReading(charge: 52, isOnAdapter: true, flow: -14, supply: 28).standing(limit: 80) == .helping)
        #expect(BatteryReading(charge: 90, isOnAdapter: true, flow: -14, supply: 28).standing(limit: 80) == .helping)
        // The same with an adapter that gives nothing: macOS lets the battery run down to its limit.
        #expect(BatteryReading(charge: 90, isOnAdapter: true, flow: -14, supply: 0.2).standing(limit: 80) == .sinking)
        #expect(BatteryReading(charge: 90, isOnAdapter: true).standing(limit: 80) == .sinking)
        for charge in 79...81 { #expect(BatteryReading(charge: charge, isOnAdapter: true, flow: -0.4, supply: 20).standing(limit: 80) == .held) }
        #expect(BatteryReading(charge: 78, isOnAdapter: true).standing(limit: 80) == .resting && BatteryReading(charge: 70, isOnAdapter: true).standing(limit: nil) == .resting)
        #expect(BatteryReading(charge: 100, isOnAdapter: true).standing(limit: nil) == .full)
    }

    @Test func theTimeToALevelIsWhatIsLeftDividedByWhatIsDrawn() {
        // A quarter of 60 Wh at 12 W lasts an hour and a quarter.
        #expect(BatteryReading(charge: 85, load: 12, capacity: 60).minutes(downTo: 60) == 75)
        #expect(BatteryReading(charge: 60, load: 12, capacity: 60).minutes(downTo: 60) == nil)
        #expect(BatteryReading(charge: 85, load: 0, capacity: 60).minutes(downTo: 60) == nil && BatteryReading(charge: 85, load: 12).minutes(downTo: 60) == nil)
    }

    @Test func thisMacAnswers() {
        // A desktop Mac has no battery and says so; a laptop reports a level that makes sense.
        if let reading = Battery.reading() { #expect((0...100).contains(reading.charge)) }
    }
}

/// A Mac with the adapter switch of current firmware, and a battery whose level the test sets.
private final class Laptop: @unchecked Sendable {
    let bus: FakeSensors
    var charge: Int? = 90
    /// How the Mac reacts to the switch: a real one changes over, an odd one does not.
    var changesOver = true
    /// The lid is closed, and only the adapter keeps the Mac awake.
    var isShut = false

    init(key: String = "CHIE", cell: Float = 30) {
        bus = FakeSensors([key: SensorValue(type: key == "CHIE" ? "hex_" : "ui8 ", bytes: [0]), "TB0T": FakeSensors.float(cell)])
    }

    var drain: Drain {
        Drain(bus: bus, charge: { self.charge }, isOnBattery: { self.changesOver && self.bus.read("CHIE")?.bytes == [0x08] },
              isShut: { self.isShut }, pause: { _ in })
    }
}

struct DrainTests {
    @Test func theAdapterIsIgnoredUntilTheLevelIsReached() {
        let laptop = Laptop(), drain = laptop.drain
        #expect(Drain.isOffered(by: laptop.bus) && drain.report() == DrainReport(state: .idle))
        #expect(drain.start(to: 60) == DrainReport(state: .draining, target: 60) && laptop.bus.writes == ["CHIE=08"])
        laptop.charge = 75
        #expect(drain.tick().state == .draining && drain.tick().state == .draining)
        laptop.charge = 60
        #expect(drain.tick() == DrainReport(state: .done, target: 60))
        #expect(laptop.bus.writes == ["CHIE=08", "CHIE=00"] && !drain.isActive)
        // Nothing more happens once it is over.
        #expect(drain.tick().state == .done && laptop.bus.writes.count == 2)
    }

    @Test func neverBelowTwentyPercentAndNeverWithoutSense() {
        let laptop = Laptop(), drain = laptop.drain
        for target in [19, 0, -5, 96, 100] { #expect(drain.start(to: target).state == .refused) }
        // Already there: nothing to use up, and nothing is written.
        laptop.charge = 55
        #expect(drain.start(to: 60) == DrainReport(state: .done, target: 60))
        // A Mac without a battery, or without the switch.
        laptop.charge = nil
        #expect(drain.start(to: 60).state == .refused && laptop.bus.writes.isEmpty)
        let bare = FakeSensors(["TB0T": FakeSensors.float(30)])
        #expect(!Drain.isOffered(by: bare) && Drain(bus: bare, charge: { 90 }, isOnBattery: { false }, isShut: { false }, pause: { _ in }).start(to: 60).state == .refused)

        // The floor holds even if the level reported jumps past the target.
        let other = Laptop(), running = other.drain
        _ = running.start(to: 20)
        other.charge = 12
        #expect(running.tick().state == .done && other.bus.writes.last == "CHIE=00")
    }

    @Test func aWarmBatteryGetsItsAdapterBack() {
        let hot = Laptop(cell: 46)
        #expect(hot.drain.start(to: 60).state == .warm && hot.bus.writes.isEmpty)

        let laptop = Laptop(), drain = laptop.drain
        _ = drain.start(to: 60)
        laptop.bus.set("TB0T", FakeSensors.float(45))
        #expect(drain.tick() == DrainReport(state: .warm, target: 60) && laptop.bus.writes.last == "CHIE=00")
    }

    @Test func aClosedMacKeepsItsAdapterAndStaysAwake() {
        let closed = Laptop()
        closed.isShut = true
        #expect(closed.drain.start(to: 60).state == .shut && closed.bus.writes.isEmpty)

        let laptop = Laptop(), drain = laptop.drain
        _ = drain.start(to: 60)
        laptop.isShut = true
        #expect(drain.tick() == DrainReport(state: .shut, target: 60) && laptop.bus.writes.last == "CHIE=00")
    }

    @Test func theSwitchIsOnlyBelievedOnceTheMacRunsOnItsBattery() {
        let laptop = Laptop(), drain = laptop.drain
        laptop.changesOver = false
        _ = drain.start(to: 60)
        // The first look comes too early to judge.
        #expect(drain.tick().state == .draining)
        #expect(drain.tick().state == .refused && laptop.bus.writes == ["CHIE=08", "CHIE=00"])

        // A firmware that refuses the write, or says yes and keeps its value.
        let locked = Laptop()
        locked.bus.locked = ["CHIE"]
        #expect(locked.drain.start(to: 60).state == .refused)
        let deaf = Laptop()
        deaf.bus.deaf = ["CHIE"]
        #expect(deaf.drain.start(to: 60).state == .refused)
        // Someone else flipped the switch back: that is not fought over.
        let shared = Laptop(), other = shared.drain
        _ = other.start(to: 60)
        shared.bus.set("CHIE", SensorValue(type: "hex_", bytes: [0]))
        shared.bus.clearWrites()
        #expect(other.tick().state == .refused && shared.bus.writes.isEmpty)
    }

    @Test func aControllerThatCarriesAWriteOutAMomentLaterIsGivenThatMoment() {
        let laptop = Laptop()
        laptop.bus.lag = 4
        let drain = laptop.drain
        #expect(drain.start(to: 60).state == .draining && laptop.bus.writes == ["CHIE=08"])
        drain.stop()
        #expect(laptop.bus.writes == ["CHIE=08", "CHIE=00"] && laptop.bus.read("CHIE")?.bytes == [0])
    }

    @Test func aSwitchSomeoneElseFlippedIsLeftAlone() {
        // Another program is running its own discharge.
        let laptop = Laptop()
        laptop.bus.set("CHIE", SensorValue(type: "hex_", bytes: [0x08]))
        laptop.charge = 50
        let drain = laptop.drain
        #expect(drain.start(to: 60).state == .done && drain.start(to: 5).state == .refused && laptop.bus.writes.isEmpty)
        // Only an explicit stop, as after a helper that died, puts it back.
        drain.stop()
        #expect(laptop.bus.writes == ["CHIE=00"])
    }

    @Test func olderFirmwareNamesTheSwitchDifferently() {
        let laptop = Laptop(key: "CH0I")
        let drain = Drain(bus: laptop.bus, charge: { 90 }, isOnBattery: { true }, isShut: { false }, pause: { _ in })
        #expect(drain.start(to: 50).state == .draining && laptop.bus.writes == ["CH0I=01"])
        drain.stop()
        #expect(laptop.bus.writes == ["CH0I=01", "CH0I=00"] && drain.report() == DrainReport(state: .idle))
    }
}

@Suite(.serialized)
struct BatteryKeeperTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let queue = DispatchQueue(label: "test.helper")

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private var marker: String { directory.appending(path: "\(Identity.helper).battery").path }

    @Test func aDischargeLastsAsLongAsTheAppStaysConnected() {
        let laptop = Laptop(), keeper = BatteryKeeper(drain: laptop.drain, queue: queue, every: 60, directory: directory), peer = Peer()
        queue.sync {
            #expect(keeper.answer(.drain(to: 150), from: peer) == nil && keeper.answer(.drain(to: 10), from: peer) == nil)
            #expect(keeper.answer(.drain(to: 60), from: peer)?.state == .draining && FileManager.default.fileExists(atPath: marker))
            peer.end()
            #expect(laptop.bus.writes == ["CHIE=08", "CHIE=00"] && !FileManager.default.fileExists(atPath: marker))
            #expect(keeper.answer(.report, from: Peer())?.state == .idle)
            _ = keeper.answer(.drain(to: 60), from: peer)
            #expect(keeper.answer(.stop, from: peer)?.state == .idle && laptop.bus.writes.last == "CHIE=00")
        }
        #expect(BatteryKeeper(drain: nil, queue: queue, directory: directory).answer(.drain(to: 60), from: peer)?.state == .refused)
    }

    @Test func whenTheLevelIsReachedTheAppLosesTheLine() async {
        final class Line: @unchecked Sendable { var isCut = false }
        let laptop = Laptop(), keeper = BatteryKeeper(drain: laptop.drain, queue: queue, every: 0.02, directory: directory), line = Line()
        // The helper keeps a peer for as long as its connection lives; so does the test.
        let peer = Peer { line.isCut = true }
        queue.sync { _ = keeper.answer(.drain(to: 60), from: peer) }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(!line.isCut)
        queue.sync { laptop.charge = 60 }
        for _ in 0..<400 where !queue.sync(execute: { line.isCut }) { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(line.isCut && queue.sync { keeper.answer(.report, from: Peer()) } == DrainReport(state: .done, target: 60))
        #expect(laptop.bus.read("CHIE")?.bytes == [0])
    }

    @Test func aHelperThatDiedDuringADischargeIsCleanedUpByTheNextOne() {
        let laptop = Laptop()
        laptop.bus.set("CHIE", SensorValue(type: "hex_", bytes: [0x08]))
        FileManager.default.createFile(atPath: marker, contents: nil)
        BatteryKeeper(drain: laptop.drain, queue: queue, directory: directory).recover()
        #expect(laptop.bus.writes == ["CHIE=00"] && !FileManager.default.fileExists(atPath: marker))
        // Without a marker the switch belongs to someone else.
        laptop.bus.set("CHIE", SensorValue(type: "hex_", bytes: [0x08]))
        laptop.bus.clearWrites()
        BatteryKeeper(drain: laptop.drain, queue: queue, directory: directory).recover()
        #expect(laptop.bus.writes.isEmpty)
    }
}
