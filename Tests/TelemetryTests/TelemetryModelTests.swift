import ForcequitterKit
import Foundation
import Hardware
import Testing
@testable import ModuleKit
@testable import Telemetry
@testable import TelemetryCore

/// A machine whose readings and ports the test decides.
private final class FakeMachine: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Snapshot()
    private var listening: [ListeningPort] = []
    private var ended: [pid_t] = []
    private var looks: [Telemetry.Wanted] = []
    var refusesToEnd = false

    /// What each look was asked to bring.
    var wanted: [Telemetry.Wanted] { lock.withLock { looks } }
    func asked(_ wanted: Telemetry.Wanted) { lock.withLock { looks.append(wanted) } }

    var snapshot: Snapshot {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    var ports: [ListeningPort] {
        get { lock.withLock { listening } }
        set { lock.withLock { listening = newValue } }
    }

    var endedPids: [pid_t] { lock.withLock { ended } }

    var world: TelemetryModel.World {
        .init(snapshot: { wanted in
            self.asked(wanted)
            return self.snapshot
        }, ports: { self.ports }, end: { pid in
            self.lock.withLock {
                guard !self.refusesToEnd else { return false }
                self.ended.append(pid)
                self.listening.removeAll { $0.pid == pid }
                return true
            }
        })
    }
}

@MainActor
@Suite(.serialized)
struct TelemetryModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let pulse = Pulse()

    private func context() -> ModuleContext {
        ModuleContext(host: ModuleHost(root: .off), directory: directory, pulse: pulse)
    }

    private func model(_ machine: FakeMachine, shown: Set<TelemetryModel.Reading> = [], isLive: Bool = false) -> TelemetryModel {
        TelemetryModel(context: context(), world: machine.world, isLive: isLive, userName: "Ada", shown: shown)
    }

    private func reading(load: Double = 0.1, _ change: (inout Snapshot) -> Void = { _ in }) -> Snapshot {
        var snapshot = Snapshot()
        snapshot.cores = [load, load]
        snapshot.memoryUsed = 8 << 30
        snapshot.memoryTotal = 16 << 30
        change(&snapshot)
        return snapshot
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theHeadlinePutsTheWorstNewsFirst() {
        let model = model(FakeMachine())
        #expect(model.headline == Headline(title: "One moment, Ada.", detail: "Taking a first look at the machine."))
        // Loads and rates need two looks.
        model.take(reading())
        #expect(!model.hasReadings)
        model.take(reading { $0.temperatures = Temperatures(processor: 68.4); $0.fans = [Fan(speed: 0, minimum: 1200, maximum: 5779)] })
        #expect(model.headline == Headline(title: "All calm, Ada.", detail: "Hottest core 68°. Fans are off."))

        model.take(reading(load: 0.9) { $0.fans = [Fan(speed: 2412, minimum: 1200, maximum: 5779), Fan(speed: 1800, minimum: 1200, maximum: 6241)] })
        #expect(model.headline == Headline(title: "Hard at work, Ada.", detail: "Fans at 2412 rpm."))
        // A Mac without sensors or fans still has something true to say.
        model.take(reading())
        #expect(model.headline == Headline(title: "All calm, Ada.", detail: nil))

        model.take(reading { $0.pressure = .warning; $0.swapUsed = 3 << 30 })
        #expect(model.headline.title == "Memory is tight, Ada." && model.headline.isAlert && model.headline.detail == "3.0 GB are swapped out to disk.")
        model.take(reading(load: 0.9) { $0.thermalState = .serious; $0.pressure = .critical })
        #expect(model.headline.title == "Running hot, Ada." && model.headline.isAlert)
    }

    @Test func historiesFillWhileTheReadingsCome() {
        let model = model(FakeMachine())
        for load in [0.0, 0.2, 0.4, 0.8] { model.take(reading(load: load) { $0.graphics = load / 2; $0.received = load * 1000 }) }
        // The first look counts for nothing: there was nothing to measure against.
        #expect(model.load.values == [0.2, 0.4, 0.8] && model.graphics.values == [0.1, 0.2, 0.4] && model.traffic.values == [200, 400, 800])
        #expect(model.now.load == 0.8)
    }

    @Test func theClockTicksOnScreenAndBeyondOnlyForTheMenuBar() async {
        let machine = FakeMachine(), context = context()
        let model = TelemetryModel(context: context, world: machine.world, isLive: true, userName: "Ada")
        model.start()
        // Switched on, nothing in the menu bar, panel closed: nothing runs.
        #expect(!pulse.isRunning && context.notes.isEmpty && model.indicators.isEmpty)

        context.watch(true)
        model.attention(true)
        #expect(pulse.period == 2 && context.notes == ["Reads the machine every 2 s"])
        context.watch(false)
        model.attention(false)
        #expect(!pulse.isRunning)

        // A reading goes into the menu bar: now the clock runs with the panel closed, and says why.
        model.setShown(.processor, true)
        #expect(pulse.isRunning && pulse.period == 4 && context.notes == ["Reads the machine every 4 s for the menu bar"], "the menu bar alone is looked after at a slower pace")
        // With the readings on screen as well it is the pace of the screen, and back again after.
        context.watch(true)
        model.attention(true)
        #expect(pulse.period == 2 && context.notes == ["Reads the machine every 2 s for the menu bar"])
        context.watch(false)
        model.attention(false)
        #expect(pulse.period == 4 && context.notes == ["Reads the machine every 4 s for the menu bar"])
        machine.snapshot = reading(load: 0.07)
        // The two looks taken while the readings were on screen have come back by now.
        await settle { machine.wanted.count >= 2 }
        let before = machine.wanted.count
        pulse.beat()
        pulse.beat()
        // Both looks have been asked for, not only come back: what is asked for is what is counted here.
        await settle { machine.wanted.count >= before + 2 && model.hasReadings }
        // For the load alone no sensor is read; with the heat in the menu bar, the processor's and no other.
        #expect(Array(machine.wanted.dropFirst(before)) == [[], []] && machine.wanted.prefix(before).allSatisfy { $0 == .everything })
        model.setShown(.heat, true)
        pulse.beat()
        await settle { machine.wanted.count > before + 2 }
        #expect(Array(machine.wanted.dropFirst(before + 2)) == [.heat])
        model.setShown(.heat, false)
        #expect(model.indicators == [Indicator(id: "telemetry.processor", text: "\u{2007}7%", gauge: .bars([0.07, 0.07], isMinor: [false, false]))])
        // While no display is on, nobody reads it, and nothing is read.
        pulse.isResting = true
        #expect(!pulse.isRunning && pulse.hasSubscribers)
        pulse.isResting = false
        #expect(pulse.isRunning)

        // The choice is remembered, and taking the last reading out stops the clock again.
        #expect(Store<TelemetryModel.Settings>(file: directory.appending(path: "telemetry.json")).load()?.shown == [.processor])
        model.setShown(.processor, false)
        #expect(!pulse.isRunning && context.notes.isEmpty)
        context.revoke()
        #expect(context.isClear)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func theMenuBarFollowsWhatMovesAndLetsATrembleBe() {
        let model = model(FakeMachine(), shown: [.processor, .memory, .heat, .network])
        func look(load: Double, megabytes: Int = 9_000, heat: Double = 48, received: Double = 3_000) {
            model.take(reading(load: load) { $0.memoryUsed = UInt64(megabytes) << 20; $0.temperatures = Temperatures(processor: heat); $0.received = received })
        }
        look(load: 0.10)
        look(load: 0.10)
        let first = model.indicators
        #expect(first.map(\.text) == ["10%", "\u{2007}8.8G", "48°", "↓\u{2007}\u{2007}3K"])
        // A point of load, a few megabytes, a degree, a trickle: the menu bar is not drawn again for that.
        look(load: 0.11, megabytes: 9_040, heat: 49, received: 9_000)
        #expect(model.indicators == first && model.now.load == 0.11, "the readings themselves are always the latest")
        look(load: 0.12, megabytes: 9_080, heat: 48.5, received: 4_000)
        #expect(model.indicators == first)
        // After a few looks it follows all the same, so that what it shows is never old.
        look(load: 0.12, megabytes: 9_080, heat: 48.5, received: 4_000)
        #expect(model.indicators.map(\.text) == ["12%", "\u{2007}8.9G", "49°", "↓\u{2007}\u{2007}4K"])
        // What moves is shown at once: load, memory, heat, traffic, each by itself.
        let steps: [(Double, Int, Double, Double, String)] = [(0.17, 9_080, 48.5, 4_000, "17%"), (0.17, 9_300, 48.5, 4_000, "\u{2007}9.1G"), (0.17, 9_300, 51, 4_000, "51°"),
                                                               (0.17, 9_300, 51, 600_000, "↓586K")]
        for (index, step) in steps.enumerated() {
            look(load: step.0, megabytes: step.1, heat: step.2, received: step.3)
            #expect(model.indicators[index].text == step.4)
        }
        // Whatever crosses a line that changes its colour is shown too, however small the step.
        look(load: 0.88, megabytes: 9_300, heat: 51, received: 600_000)
        look(load: 0.91, megabytes: 9_300, heat: 51, received: 600_000)
        #expect(model.indicators[0].isAlert && model.indicators[0].text == "91%")
        // While the readings are on screen the menu bar follows them look by look.
        model.attention(true)
        look(load: 0.92, megabytes: 9_300, heat: 51, received: 600_000)
        #expect(model.indicators[0].text == "92%")
    }

    @Test func readingsForTheMenuBarKeepTheirWidth() {
        let model = model(FakeMachine(), shown: [.processor, .memory, .heat, .network])
        model.take(reading())
        model.take(reading(load: 1) { $0.memoryUsed = 19_756_849_561; $0.temperatures = Temperatures(processor: 101.4); $0.received = 1_258_291 })
        #expect(model.indicators.map(\.text) == ["100%", "18.4G", "101°", "↓1.2M"])
        model.take(reading(load: 0.04) { $0.memoryUsed = 9 << 30; $0.temperatures = Temperatures(processor: 38); $0.received = 84_000 })
        #expect(model.indicators.map(\.text) == ["\u{2007}4%", "\u{2007}9.0G", "38°", "↓\u{2007}82K"])
        // Each reading brings a gauge of its own kind, and says when it is out of the ordinary.
        model.take(reading(load: 0.95) { $0.memoryUsed = 12 << 30; $0.pressure = .warning; $0.temperatures = Temperatures(processor: 93); $0.isEfficiency = [true, false] })
        #expect(model.indicators.map(\.isAlert) == [true, true, true, false])
        #expect(model.indicators[0].gauge == .bars([0.95, 0.95], isMinor: [true, false]) && model.indicators[1].gauge == .ring(0.75))
        #expect(model.indicators[2].gauge == .column(0.9))
        if case .trace(let values) = model.indicators[3].gauge { #expect(!values.isEmpty && values.allSatisfy { (0...1).contains($0) }) } else { Issue.record("no trace") }
        // A Mac that hands out no temperature has no such reading, instead of a made-up one.
        model.take(reading())
        #expect(model.indicators.map(\.id) == ["telemetry.processor", "telemetry.memory", "telemetry.network"] && model.indicators.allSatisfy { !$0.isAlert })
        // More cores than fit are shown in groups of neighbours.
        let many = TelemetryModel.bars((0..<28).map { Double($0) / 28 }, isMinor: [Bool](repeating: true, count: 4) + [Bool](repeating: false, count: 24))
        #expect(many.values.count == 10 && many.isMinor.prefix(2) == [true, false] && abs(many.values[0] - 1.0 / 28) < 0.0001)
        #expect(TelemetryModel.bars([0.1, 0.2], isMinor: []).isMinor == [false, false])
    }

    @Test func portsAreListedSearchedAndEnded() async {
        let machine = FakeMachine()
        machine.ports = [ListeningPort(port: 3000, pid: 10, path: "/opt/homebrew/bin/node", isLocal: true),
                         ListeningPort(port: 5432, pid: 11, path: "/opt/homebrew/bin/postgres", isLocal: true),
                         ListeningPort(port: 8080, pid: 12, path: "/usr/bin/python3", isLocal: false)]
        let model = model(machine)
        model.area = .ports
        await settle { model.ports.count == 3 }
        #expect(model.headline.title == "3 ports are open." && model.isSearchable && model.prompt == "Search ports")
        model.query = "80"
        #expect(model.visiblePorts.map(\.port) == [8080])
        model.query = "NODE"
        #expect(model.visiblePorts.map(\.port) == [3000])
        model.query = ""

        model.end(machine.ports[0])
        await settle { model.ports.count == 2 }
        #expect(machine.endedPids == [10] && model.headline == Headline(title: "Port 3000 is free.", detail: "node was ended."))
        machine.refusesToEnd = true
        model.end(machine.ports[0])
        await settle { model.headline.isAlert }
        #expect(model.headline.title == "postgres holds on to port 5432." && model.ports.count == 2)
        // The overview has nothing to search; typing there goes to the palette.
        model.area = .overview
        #expect(!model.isSearchable)
    }

    @Test func thePaletteEndsAListenerByItsPort() async throws {
        #expect(TelemetryModel.port(in: "port 3000") == 3000 && TelemetryModel.port(in: ":8080") == 8080 && TelemetryModel.port(in: " Port 22 ") == 22)
        for query in ["3000", "port", "port 99999", "port x", ":", "report 3000", "port 30 00"] {
            #expect(TelemetryModel.port(in: query) == nil, "\(query)")
        }
        let machine = FakeMachine()
        machine.ports = [ListeningPort(port: 3000, pid: 10, path: "/opt/homebrew/bin/node", isLocal: true)]
        let model = model(machine)
        model.area = .ports
        await settle { !model.ports.isEmpty }
        let answer = try #require(model.commands(matching: ":3000").first)
        #expect(answer.isAnswer && answer.title == "End node on port 3000")
        answer.run()
        await settle { model.ports.isEmpty }
        #expect(machine.endedPids == [10])
        // A port nobody listens on is nobody's to end.
        #expect(!model.commands(matching: "port 4000").contains { $0.isAnswer })

        try #require(model.commands(matching: "").first { $0.title == "Show heat in the menu bar" }).run()
        #expect(model.shown == [.heat] && model.commands(matching: "").contains { $0.title == "Take heat out of the menu bar" })
    }

    @Test func numbersAreWrittenTheWayTheyAreRead() {
        #expect(Format.percent(0.214) == "21 %" && Format.degrees(67.6) == "68°")
        #expect(Format.size(0) == "0 B" && Format.size(999) == "999 B" && Format.size(86_016) == "84 KB")
        #expect(Format.size(1_258_291) == "1.2 MB" && Format.size(19_756_849_561) == "18.4 GB" && Format.size(150 * 1_048_576) == "150 MB")
        #expect(Format.rate(1_258_291) == "1.2 MB/s")
        #expect(Format.padded("7", to: 3) == "\u{2007}\u{2007}7" && Format.padded("1234", to: 3) == "1234")
        // Four characters at most for the menu bar, always with a unit.
        #expect([0, 500, 86_016, 1_023_000, 1_258_291, 13_000_000, 1_600_000_000].map(Format.brief) == ["0K", "0K", "84K", "999K", "1.2M", "12M", "1.5G"])
    }
}
