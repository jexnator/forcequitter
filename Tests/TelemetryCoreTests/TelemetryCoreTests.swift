import Foundation
import Hardware
import Testing
import TestSupport
@testable import TelemetryCore

@Suite struct SensorTests {
    @Test func everyEncodingASensorUsesIsRead() {
        #expect(FakeSensors.float(68.25).number == 68.25)
        #expect(FakeSensors.fixed(41.5).number == 41.5 && FakeSensors.fixed(-3.25).number == -3.25)
        // Fan speeds of Intel Macs: fourteen bits, two of fraction.
        #expect(SensorValue(type: "fpe2", bytes: [0x4B, 0x00]).number == 4800)
        #expect(SensorValue(type: "ui8 ", bytes: [2]).number == 2 && SensorValue(type: "ui16", bytes: [0x01, 0x00]).number == 256)
        #expect(SensorValue(type: "ui32", bytes: [0, 0, 0x08, 0x85]).number == 2181)
        // What is not a number, or comes in the wrong length, is not guessed at.
        #expect(SensorValue(type: "ch8*", bytes: [0x41, 0x42]).number == nil && SensorValue(type: "flt ", bytes: [1, 2]).number == nil)
        #expect(SensorValue(type: "sp78", bytes: [1]).number == nil)
    }

    @Test func aMacWithAppleSiliconReportsItsHottestCoreAndItsFans() {
        let bus = FakeSensors([
            "Tp01": FakeSensors.float(48.5), "Tp05": FakeSensors.float(68.25), "Te02": FakeSensors.float(63.5),
            "Tg05": FakeSensors.float(51.25), "Tg0D": FakeSensors.float(42.5), "TB0T": FakeSensors.float(28.75), "TH0a": FakeSensors.float(33.25),
            // Sensors that are not populated answer with zero, with minus values or with nonsense.
            "Tp09": FakeSensors.float(0), "Tp0D": FakeSensors.float(-127), "Tg0X": FakeSensors.float(650),
            // Keys that look like sensors but are something else.
            "Tx00": FakeSensors.float(90), "TaLP": SensorValue(type: "ch8*", bytes: [1, 2]),
            "FNum": SensorValue(type: "ui8 ", bytes: [2]),
            "F0Ac": FakeSensors.float(0), "F0Mn": FakeSensors.float(1200), "F0Mx": FakeSensors.float(5779),
            "F1Ac": FakeSensors.float(2400), "F1Mn": FakeSensors.float(1200), "F1Mx": FakeSensors.float(6241), "F1Md": SensorValue(type: "ui8 ", bytes: [1]),
        ])
        let thermometer = Thermometer(bus: bus)
        #expect(thermometer.hasSensors && thermometer.fanCount == 2)
        #expect(thermometer.temperatures() == Temperatures(processor: 68.25, graphics: 51.25, battery: 28.75, storage: 33.25))
        #expect(thermometer.fans() == [Fan(speed: 0, minimum: 1200, maximum: 5779), Fan(speed: 2400, minimum: 1200, maximum: 6241, isHeld: true)])

        // A core heats up: the next reading shows it, without looking for the sensors again.
        let before = bus.reads
        bus.set("Te02", FakeSensors.float(91))
        #expect(thermometer.temperatures().processor == 91)
        #expect(bus.reads - before == 10)

        // The display goes dark and the graphics processor to sleep: its sensors answer with zero
        // and a few meaningless degrees. No reading, until it wakes up again.
        bus.set("Tg05", FakeSensors.float(9.2))
        bus.set("Tg0D", FakeSensors.float(0))
        #expect(thermometer.temperatures().graphics == nil)
        bus.set("Tg0D", FakeSensors.float(44.5))
        #expect(thermometer.temperatures().graphics == 44.5)
        // A sensor that was asleep when the Mac was looked at counts as soon as it answers.
        bus.set("Tp09", FakeSensors.float(95))
        #expect(thermometer.temperatures().processor == 95)
    }

    @Test func anIntelMacAndAMacWithoutSensorsAreServedAsFarAsTheyGo() {
        // Other names, another encoding, one fan.
        let intel = Thermometer(bus: FakeSensors([
            "TC0P": FakeSensors.fixed(55.5), "TC1C": FakeSensors.fixed(61), "TG0P": FakeSensors.fixed(47), "TB1T": FakeSensors.fixed(31),
            "FNum": SensorValue(type: "ui8 ", bytes: [1]), "F0Ac": SensorValue(type: "fpe2", bytes: [0x1F, 0x40]),
        ]))
        #expect(intel.temperatures() == Temperatures(processor: 61, graphics: 47, battery: 31))
        #expect(intel.fans() == [Fan(speed: 2000, minimum: 0, maximum: 0)])

        // A fanless Mac whose sensors are named in a way nobody has seen: no readings, no error.
        let unknown = Thermometer(bus: FakeSensors(["Zz00": FakeSensors.float(40), "FNum": SensorValue(type: "ui8 ", bytes: [0])]))
        #expect(!unknown.hasSensors && unknown.temperatures().isEmpty && unknown.fans().isEmpty)
        let empty = Thermometer(bus: FakeSensors([:]))
        #expect(!empty.hasSensors && empty.fanCount == 0)
    }

    @Test func aHistoryKeepsTheLastValuesAndScalesThem() {
        var history = History(capacity: 4)
        for value in [1.0, 2, 3, 4, 5, 10] { history.add(value) }
        #expect(history.values == [3, 4, 5, 10])
        // Against its own peak, for readings without a natural ceiling, such as bytes per second.
        #expect(history.scaled() == [0.3, 0.4, 0.5, 1])
        // Against a fixed ceiling, for readings that have one, such as a load.
        #expect(history.scaled(to: 20) == [0.15, 0.2, 0.25, 0.5] && history.scaled(to: 4) == [0.75, 1, 1, 1])
        #expect(History().scaled().isEmpty)
    }
}

@Suite struct CalmTests {
    private func look(at time: TimeInterval, load: Double, heat: Double? = nil, received: Double = 0) -> Snapshot {
        var look = Snapshot()
        look.at = time
        look.cores = [load, load / 2]
        look.temperatures = Temperatures(processor: heat)
        look.graphics = load
        look.received = received
        return look
    }

    @Test func aReadingArrivesByAShareThatGrowsWithTheTimeItStandsFor() {
        var calm = Calm()
        // The first look is shown as it is.
        #expect(calm.take(look(at: 100, load: 0.1, heat: 50, received: 1000)).cores == [0.1, 0.05])
        // Two seconds of full load: about three fifths of the way there.
        let burst = calm.take(look(at: 102, load: 1, heat: 80, received: 0))
        #expect(abs(burst.cores[0] - 0.637) < 0.01 && abs(burst.cores[1] - 0.3185) < 0.01 && abs((burst.graphics ?? 0) - 0.637) < 0.01)
        #expect(abs((burst.temperatures.processor ?? 0) - 67.9) < 0.2 && abs(burst.received - 403) < 5)
        // The load lasts: shown in full within three looks.
        _ = calm.take(look(at: 104, load: 1))
        #expect(calm.take(look(at: 106, load: 1)).load > 0.7 && calm.take(look(at: 108, load: 1)).cores[0] > 0.97)
        // What does not change stays where it is, to the digit.
        var steady = Calm()
        _ = steady.take(look(at: 1, load: 0.25))
        #expect(steady.take(look(at: 3, load: 0.25)).cores == [0.25, 0.125])
    }

    @Test func aLookRightAfterAnotherCountsForAlmostNothingAndALateOneForAll() {
        var calm = Calm()
        _ = calm.take(look(at: 10, load: 0.08))
        // The panel is opened between two ticks: twenty milliseconds were measured, and one busy tick reads as full load.
        let noise = calm.take(look(at: 10.02, load: 1))
        #expect(noise.cores[0] < 0.09)
        // After a long rest the new value is simply the value.
        #expect(abs(calm.take(look(at: 70, load: 0.5)).cores[0] - 0.5) < 0.001)
        // A look without a time of its own, or one that is older than the last, is shown as it is.
        #expect(calm.take(look(at: 0, load: 0.9)).cores[0] == 0.9 && calm.take(look(at: 0, load: 0.2)).cores[0] == 0.2)
    }

    @Test func whatHasNoCounterpartIsTakenAsItComes() {
        var calm = Calm()
        _ = calm.take(look(at: 1, load: 0.2, heat: nil))
        // A sensor that only now answers, and a Mac that woke with another number of cores.
        var later = look(at: 3, load: 0.6, heat: 70)
        later.cores = [0.6, 0.6, 0.6]
        later.memoryUsed = 42
        let shown = calm.take(later)
        #expect(shown.temperatures.processor == 70 && shown.cores == [0.6, 0.6, 0.6] && shown.memoryUsed == 42)
        // A reading that went away is gone, not kept alive by its past.
        var gone = look(at: 5, load: 0.6, heat: nil)
        gone.graphics = nil
        #expect(calm.take(gone).temperatures.processor == nil && calm.take(gone).graphics == nil)
    }
}

@Suite struct MeterTests {
    @Test func thisMacIsReadWithoutAnyPrivilege() async throws {
        let telemetry = Telemetry(sensors: { nil })
        _ = await telemetry.snapshot()
        // Loads and rates are differences, so they need a second look.
        try await Task.sleep(for: .milliseconds(120))
        let snapshot = await telemetry.snapshot()

        #expect(snapshot.cores.count == ProcessInfo.processInfo.activeProcessorCount)
        #expect(snapshot.cores.allSatisfy { (0...1).contains($0) } && (0...1).contains(snapshot.load))
        #expect(snapshot.isSlower.count == snapshot.cores.count)
        #expect(snapshot.memoryTotal == ProcessInfo.processInfo.physicalMemory)
        #expect(snapshot.memoryUsed > 0 && snapshot.memoryUsed < snapshot.memoryTotal)
        #expect(snapshot.received >= 0 && snapshot.sent >= 0)
        // Every look knows when it was taken, which is what calming the readings goes by.
        #expect(snapshot.at > 0 && snapshot.at <= ProcessInfo.processInfo.systemUptime)
        if let graphics = snapshot.graphics { #expect((0...1).contains(graphics)) }
        // Without a sensor controller there are no temperatures and no fans, and everything else still stands.
        #expect(snapshot.temperatures.isEmpty && snapshot.fans.isEmpty)
    }

    @Test func theSlowerCoresAreFoundOnEveryChip() {
        // Marked in the device tree: two efficiency cores, eight performance cores.
        let marked: [Character?] = ["E", "E"] + [Character?](repeating: "P", count: 8)
        #expect(ProcessorMeter.slower(clusters: marked, count: 2) == [true, true] + [Bool](repeating: false, count: 8))
        #expect(ProcessorMeter.slower(clusters: marked, count: nil).count { $0 } == 2, "the mark alone is enough")
        // Under other letters, and with the slower cores in the majority: the kernel's number decides.
        let other: [Character?] = [Character?](repeating: "P", count: 6) + [Character?](repeating: "M", count: 12)
        #expect(ProcessorMeter.slower(clusters: other, count: 12) == [Bool](repeating: false, count: 6) + [Bool](repeating: true, count: 12))
        // No letters at all: by number, the first ones.
        #expect(ProcessorMeter.slower(clusters: [nil, nil, nil], count: 1) == [true, false, false])
        // One kind only.
        #expect(ProcessorMeter.slower(clusters: [nil, nil], count: nil) == [false, false] && ProcessorMeter.slower(clusters: ["P", "P"], count: 2) == [false, false])
        // Whatever this Mac has: names go with kinds.
        let meter = ProcessorMeter()
        #expect(meter.kinds.count == (meter.isSlower.contains(true) ? 2 : 0))
    }

    @Test func ratesAreDifferencesOverTime() {
        var meter = NetworkMeter()
        // The first look has nothing to compare with.
        let first = meter.rates(now: 100)
        #expect(first.received == 0 && first.sent == 0)
        let second = meter.rates(now: 102)
        #expect(second.received >= 0 && second.sent >= 0)
        // A clock that did not move gives no rate rather than a division by zero.
        let third = meter.rates(now: 102)
        #expect(third.received == 0 && third.sent == 0)
        // The totals only ever grow while the Mac is up.
        let totals = NetworkMeter.totals(), later = NetworkMeter.totals()
        #expect(later.received >= totals.received && later.sent >= totals.sent)
    }
}

@Suite(.serialized) struct PortTests {
    /// Opens a listening socket in this process and returns it with the port the kernel chose.
    private func listen(on address: String) throws -> (socket: Int32, port: UInt16) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        var name = sockaddr_in()
        name.sin_len = UInt8(MemoryLayout<sockaddr_in>.stride)
        name.sin_family = sa_family_t(AF_INET)
        name.sin_addr.s_addr = inet_addr(address)
        let bound = withUnsafePointer(to: &name) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.stride)) } }
        try #require(bound == 0 && Darwin.listen(descriptor, 1) == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.stride)
        _ = withUnsafeMutablePointer(to: &name) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
        return (descriptor, UInt16(bigEndian: name.sin_port))
    }

    @Test func aListeningSocketIsFoundWithItsOwnerAndItsReach() throws {
        let local = try listen(on: "127.0.0.1"), open = try listen(on: "0.0.0.0")
        defer { close(open.socket) }
        let listening = Ports.listening()
        let mine = try #require(listening.first { $0.port == local.port })
        #expect(mine.pid == getpid() && mine.isLocal && mine.isOwn && !mine.name.isEmpty && mine.path.hasPrefix("/"))
        // Bound to every address, it can be reached from the network, and the row says so.
        #expect(listening.first { $0.port == open.port }?.isLocal == false)
        // The same socket by the way that is there if the tool should ever be gone or change.
        #expect(Ports.sockets(of: getpid()).contains { $0.port == local.port && $0.isLocal } && Ports.sockets(of: getpid()).contains { $0.port == open.port && !$0.isLocal })
        // One line per port and process, however many addresses it listens on.
        #expect(Set(listening.map(\.id)).count == listening.count)
        // A socket that only connects, or one that is closed, is no listener.
        close(local.socket)
        #expect(!Ports.listening().contains { $0.port == local.port })
    }

    @Test func aListenerIsEndedAndItsPortIsFreeAgain() throws {
        // Find a free port, then let a program of its own listen on it.
        let probe = try listen(on: "127.0.0.1")
        close(probe.socket)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        server.arguments = ["-l", "127.0.0.1", "\(probe.port)"]
        server.currentDirectoryURL = URL(fileURLWithPath: "/usr/share")
        server.standardInput = Pipe()
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer { if server.isRunning { server.terminate() } }

        var holder: ListeningPort?
        for _ in 0..<100 where holder == nil {
            holder = Ports.listening().first { $0.port == probe.port }
            if holder == nil { usleep(20_000) }
        }
        let found = try #require(holder)
        #expect(found.pid == server.processIdentifier && found.name == "nc" && found.folder == "/usr/share")
        // The number of a process that does not hold that port says that it is not the one that was meant.
        #expect(!Ports.end(ListeningPort(port: probe.port &+ 1, pid: found.pid, path: found.path, isLocal: true)) && server.isRunning)
        #expect(Ports.end(found))
        server.waitUntilExit()
        #expect(!Ports.listening().contains { $0.port == probe.port })

        // What is gone, what is not ours and what must never be ended is refused.
        #expect(!Ports.end(found))
        for pid in [0, 1, getpid()] { #expect(!Ports.end(ListeningPort(port: probe.port, pid: pid, path: "/sbin/launchd", isLocal: true))) }
    }
}
