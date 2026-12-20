import ForcequitterKit
import Foundation
import Testing
@testable import ModuleKit
@testable import Radar
@testable import RadarCore

/// A network that exists only here, and a clock the test moves.
private final class Bench: @unchecked Sendable {
    private let lock = NSLock()
    private var result = Look.devices([])
    private var count = 0
    private var time = Date(timeIntervalSince1970: 1_797_768_612)
    private var copied: [String] = []
    private var opened = 0
    private var measured = 0
    private var cancelled = 0
    private var bytes: (received: UInt64, sent: UInt64) = (0, 0)
    private var pending: CheckedContinuation<SpeedResult?, Never>?

    static let router = Device(mac: "44:df:65:01:02:03", ip: "10.0.0.1", vendor: "Router Works", kind: .router)
    static let mac = Device(mac: "ae:22:90:aa:bb:cc", ip: "10.0.0.20", name: "Adas-MacBook", kind: .thisMac)
    static let speaker = Device(mac: "28:24:ff:00:00:09", ip: "10.0.0.56", name: "kitchen", announcement: "Linux UPnP/1.0 Sonos/80.1", kind: .speaker)
    static let guest = Device(mac: "ce:11:22:33:44:55", ip: "10.0.0.9", kind: .hidden)

    var looks: Int { lock.withLock { count } }
    var clipboard: [String] { lock.withLock { copied } }
    var settingsOpened: Int { lock.withLock { opened } }

    func set(_ look: Look) { lock.withLock { result = look } }

    var measurements: Int { lock.withLock { measured } }
    var cancels: Int { lock.withLock { cancelled } }
    var isWaiting: Bool { lock.withLock { pending != nil } }

    /// Lets traffic pass, as a running measurement does.
    func move(received: UInt64, sent: UInt64) { lock.withLock { bytes = (bytes.received + received, bytes.sent + sent) } }

    /// The tool reports, or gives up.
    func report(_ result: SpeedResult?) {
        lock.withLock { let waiting = pending; pending = nil; return waiting }?.resume(returning: result)
    }
    func pass(_ seconds: TimeInterval) { lock.withLock { time += seconds } }

    var world: RadarModel.World {
        RadarModel.World(scan: { self.lock.withLock { self.count += 1; return self.result } }, now: { self.lock.withLock { self.time } },
                         copy: { text in self.lock.withLock { self.copied.append(text) } }, openSettings: { self.lock.withLock { self.opened += 1 } },
                         measure: {
                             self.lock.withLock { self.measured += 1 }
                             return ({ await withCheckedContinuation { waiting in self.lock.withLock { self.pending = waiting } } },
                                     { self.lock.withLock { self.cancelled += 1 }; self.report(nil) })
                         },
                         traffic: { self.lock.withLock { self.bytes } }, canMeasure: true)
    }
}

@MainActor
@Suite(.serialized)
struct RadarModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func model(_ bench: Bench, isLive: Bool = false) -> (RadarModel, ModuleContext) {
        let context = ModuleContext(host: ModuleHost(root: .off), directory: directory, pulse: Pulse())
        return (RadarModel(context: context, world: bench.world, isLive: isLive), context)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theNetworkIsOnlyAskedWhenSomeoneLooksAndNotEveryTime() async {
        let bench = Bench(), (model, context) = model(bench)
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker]))
        model.start()
        #expect(bench.looks == 0 && context.isClear && model.headline.title == "Who is on this network?")

        model.attention(true)
        #expect(model.isLooking && model.headline.title == "Looking around.")
        await settle { !model.isLooking }
        #expect(bench.looks == 1 && model.headline == Headline(title: "3 devices on this network.", detail: "None of them is new."))
        // Opening the panel again a moment later does not knock on every door again.
        model.attention(false)
        model.attention(true)
        #expect(bench.looks == 1)
        bench.pass(301)
        model.attention(true)
        await settle { bench.looks == 2 && !model.isLooking }
        #expect(bench.looks == 2)
        // Asking for it always looks, but never twice at once.
        model.actions[0].run()
        #expect(!model.actions[0].isEnabled)
        model.scan()
        await settle { !model.isLooking }
        #expect(bench.looks == 3 && context.isClear, "nothing runs or lingers between looks")
    }

    @Test func aDeviceThatWasNotThereBeforeStandsOutAndIsRememberedAcrossLaunches() async {
        let bench = Bench(), (model, _) = model(bench, isLive: true)
        bench.set(.devices([Bench.router, Bench.mac]))
        model.scan()
        await settle { model.total == 2 }
        #expect(model.devices.allSatisfy { !$0.isNew })

        bench.set(.devices([Bench.router, Bench.mac, Bench.guest, Bench.speaker]))
        model.scan()
        await settle { model.total == 4 }
        #expect(model.devices.filter(\.isNew).map(\.ip) == ["10.0.0.9", "10.0.0.56"])
        #expect(model.headline.detail == "2 were not here the last time.")

        // The next launch knows them all.
        let (next, _) = self.model(bench, isLive: true)
        next.scan()
        await settle { next.total == 4 }
        #expect(next.devices.allSatisfy { !$0.isNew } && next.headline.detail == "None of them is new.")
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func noNetworkAndNoPermissionAreSaidPlainly() async {
        let bench = Bench(), (model, _) = model(bench)
        bench.set(.offline)
        model.scan()
        await settle { model.look == .offline }
        #expect(model.headline.title == "This Mac is on no network." && !model.headline.isAlert)

        bench.set(.blocked)
        model.scan()
        await settle { model.look == .blocked }
        #expect(model.headline.title == "macOS keeps the network to itself." && model.headline.isAlert && model.headline.offer?.title == "Open settings")
        model.headline.offer?.run()
        #expect(bench.settingsOpened == 1 && model.devices.isEmpty)
    }

    @Test func devicesCanBeSearchedAndTheirAddressesCopied() async throws {
        let bench = Bench(), (model, _) = model(bench)
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker, Bench.guest]))
        model.scan()
        await settle { model.total == 4 }
        for (query, hits) in [("kitchen", ["10.0.0.56"]), ("SONOS", ["10.0.0.56"]), ("router", ["10.0.0.1"]), ("10.0.0.2", ["10.0.0.20"]), ("ce:11", ["10.0.0.9"]),
                              ("speaker", ["10.0.0.56"]), ("nothing", [])] {
            model.query = query
            #expect(model.devices.map(\.ip) == hits, "\(query)")
        }
        #expect(model.total == 4 && model.prompt == "Search devices" && model.isSearchable)
        model.query = ""

        model.scope = "details"
        #expect(model.area == .details && model.scopes.map(\.title) == ["Devices", "Details", "Speed"])
        model.scope = "nonsense"
        #expect(model.area == .devices)
        model.copy(Bench.speaker.ip, as: "Address")
        #expect(bench.clipboard == ["10.0.0.56"] && model.headline == Headline(title: "Address copied.", detail: "10.0.0.56"))
        try #require(model.commands(matching: "").first).run()
        #expect(model.isLooking)
    }

    @Test func theConnectionIsMeasuredWithADialThatFollowsTheLine() async throws {
        let pulse = Pulse()
        let context = ModuleContext(host: ModuleHost(root: .off), directory: directory, pulse: pulse)
        let bench = Bench(), model = RadarModel(context: context, world: bench.world, isLive: true)
        model.scope = "speed"
        context.watch(true)
        #expect(model.headline.title == "How fast is this line?" && !model.isSearchable && model.actions.map(\.label) == ["Measure the connection"])
        #expect(!pulse.isRunning, "nothing runs before a measurement is asked for")

        model.actions[0].run()
        await settle { bench.isWaiting }
        #expect(model.isMeasuring && pulse.period == 0.25 && context.notes == ["Follows the measurement of the connection"])
        #expect(model.states.map(\.title) == ["Measuring"] && model.actions.map(\.label) == ["Call the measurement off"])
        // What goes through the line is what the dial shows.
        pulse.beat()
        bench.move(received: 8_000_000, sent: 1_000_000)
        try? await Task.sleep(for: .milliseconds(40))
        pulse.beat()
        guard case .measuring(let down, let up) = model.phase else { Issue.record("not measuring"); return }
        #expect(down > up && down > 100_000_000 && model.headline.title == "Measuring the way down.")
        // A second request while one runs is not a second measurement.
        model.measure()
        #expect(bench.measurements == 1)

        bench.report(SpeedResult(date: Date(timeIntervalSince1970: 1_797_768_612), down: 281_700_000, up: 74_900_000, latency: 56, responsiveness: 210, megabytes: 334, interface: "en0"))
        await settle { !model.isMeasuring }
        #expect(model.speed?.down == 281_700_000 && model.headline.title == "282 down, 75 up." && model.states.isEmpty)
        #expect(!pulse.isRunning && context.notes.isEmpty, "the clock lasted as long as the measurement")
        // It is remembered, and the next launch shows it without measuring again.
        let next = RadarModel(context: ModuleContext(host: ModuleHost(root: .off), directory: directory, pulse: Pulse()), world: Bench().world, isLive: true)
        #expect(next.speed?.up == 74_900_000 && next.history.results.count == 1)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func aMeasurementCanBeCalledOffAndAFailureIsSaid() async {
        let bench = Bench(), (model, context) = model(bench)
        model.scope = "speed"
        model.measure()
        await settle { bench.isWaiting }
        model.states[0].end()
        await settle { !model.isMeasuring }
        #expect(bench.cancels == 1 && model.phase == .failed && model.headline.title == "The measurement did not finish." && model.speed == nil && context.notes.isEmpty)
        // Switching the module off calls a running one off as well.
        model.measure()
        await settle { bench.isWaiting }
        model.stop()
        await settle { !model.isMeasuring }
        #expect(bench.cancels == 2)
    }

    @Test func todayIsComparedWithWhatTheLineUsuallyDelivers() async {
        let bench = Bench()
        let earlier = [300.0, 310, 290].enumerated().map { SpeedResult(date: Date(timeIntervalSince1970: 1_797_000_000 + Double($0.offset) * 86_400), down: $0.element * 1_000_000, up: 70_000_000) }
        let context = ModuleContext(host: ModuleHost(root: .off), directory: directory, pulse: Pulse())
        let model = RadarModel(context: context, world: bench.world, isLive: false, speeds: earlier)
        model.scope = "speed"
        #expect(model.headline.detail == "About what this line usually delivers.")
        model.measure()
        await settle { bench.isWaiting }
        bench.report(SpeedResult(date: Date(timeIntervalSince1970: 1_797_768_612), down: 150_000_000, up: 70_000_000))
        await settle { !model.isMeasuring }
        #expect(model.headline == Headline(title: "150 down, 70 up.", detail: "50 % below what it usually delivers."))
        #expect(Speed.number(4_260_000) == "4.3" && Speed.ceiling(for: 281_700_000) == 500_000_000 && Speed.ceiling(for: 40_000_000) == 50_000_000)
        #expect(Speed.age(Date(timeIntervalSince1970: 0), now: Date(timeIntervalSince1970: 30)) == "just now" && Speed.age(Date(timeIntervalSince1970: 0), now: Date(timeIntervalSince1970: 7300)) == "2 h ago")
    }
}
