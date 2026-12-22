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
    private var urls: [URL] = []
    private var sent: [[Barred]] = []
    private var lines = 0
    private var closed = 0
    private var loss: (@Sendable () -> Void)?
    /// What a device answers to five questions in a row, what it offers, and what the helper knows.
    var answers: [TimeInterval?] = [0.004, 0.003, nil, 0.005, 0.0031]
    var offered: [Service] = []
    var tables: RadarReply?
    /// The packet filter takes no rule.
    var refuses = false
    /// What the Mac says about its own link, and how long the router takes to answer.
    var link: LinkFacts? = LinkFacts(isWireless: true, rate: 1_200_000_000, signal: -48, band: "5 GHz", standard: "Wi-Fi 6")
    var routerAnswer: TimeInterval? = 0.002

    static let router = Device(mac: "44:df:65:01:02:03", ip: "10.0.0.1", vendor: "Router Works", kind: .router)
    static let mac = Device(mac: "ae:22:90:aa:bb:cc", ip: "10.0.0.20", name: "Adas-MacBook", kind: .thisMac)
    static let speaker = Device(mac: "28:24:ff:00:00:09", ip: "10.0.0.56", name: "kitchen", announcement: "Linux UPnP/1.0 Sonos/80.1", kind: .speaker)
    static let guest = Device(mac: "ce:11:22:33:44:55", ip: "10.0.0.9", kind: .hidden)

    var looks: Int { lock.withLock { count } }
    var clipboard: [String] { lock.withLock { copied } }
    var settingsOpened: Int { lock.withLock { opened } }

    func set(_ look: Look) { lock.withLock { result = look } }

    var openedAddresses: [URL] { lock.withLock { urls } }
    /// Every set of addresses the helper was asked to shut out, in order.
    var fences: [[Barred]] { lock.withLock { sent } }
    var openLines: Int { lock.withLock { lines - closed } }
    /// The helper takes the fence down on its own.
    func loseLine() { lock.withLock { loss }?() }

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
                         traffic: { self.lock.withLock { self.bytes } }, canMeasure: true,
                         path: { (self.link, "10.0.0.1") }, echo: { _ in self.routerAnswer },
                         ping: { _, report in self.answers.forEach(report) }, services: { _ in self.offered },
                         open: { url in self.lock.withLock { self.urls.append(url) } }, tables: { self.tables },
                         connect: { onLoss in
                             self.lock.withLock { self.lines += 1; self.loss = onLoss }
                             return HelperLine(send: { call in
                                 guard case .fence(let barred) = call else { return self.tables }
                                 self.lock.withLock { self.sent.append(barred) }
                                 return RadarReply(isFenced: !self.refuses && !barred.isEmpty, didWork: !self.refuses)
                             }, close: { self.lock.withLock { self.closed += 1 } })
                         })
    }
}

@MainActor
@Suite(.serialized)
struct RadarModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func model(_ bench: Bench, isLive: Bool = false, root: RootAccess.State = .off) -> (RadarModel, ModuleContext) {
        let context = ModuleContext(host: ModuleHost(root: root), directory: directory, pulse: Pulse())
        return (RadarModel(context: context, world: bench.world, isLive: isLive), context)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theNetworkIsOnlyAskedWhenSomeoneLooksAndNotEveryTime() async {
        let bench = Bench(), (model, context) = model(bench)
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker]))
        model.start()
        #expect(bench.looks == 0 && context.notes.isEmpty && model.headline.title == "Who is on this network?", "nothing runs before anybody looks")

        model.attention(true)
        #expect(model.isLooking && model.headline.title == "Looking around.")
        await settle { !model.isLooking }
        #expect(bench.looks == 1 && model.headline == Headline(title: "3 devices on this network.", detail: "None of them is new."))
        // Opening the panel again a moment later does not knock on every door again.
        model.attention(false)
        model.attention(true)
        #expect(bench.looks == 1)
        bench.pass(31)
        model.attention(true)
        await settle { bench.looks == 2 && !model.isLooking }
        #expect(bench.looks == 2)
        // Asking for it always looks, but never twice at once.
        model.actions[0].run()
        #expect(!model.actions[0].isEnabled)
        model.scan()
        await settle { !model.isLooking }
        #expect(bench.looks == 3)
    }

    @Test func whileSomebodyWatchesRadarKeepsLookingAndNeverGetsInTheWay() async {
        let bench = Bench(), pulse = Pulse(), context = ModuleContext(host: ModuleHost(root: .off), directory: directory, pulse: pulse)
        let model = RadarModel(context: context, world: bench.world, isLive: false)
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker]))
        model.start()
        pulse.beat()
        #expect(bench.looks == 0, "out of sight the clock stands still")
        context.watch(true)
        model.attention(true)
        await settle { model.total == 3 }
        pulse.beat()
        await settle { bench.looks == 2 && !model.isLooking }
        #expect(bench.looks == 2)
        // Not while a name is being typed, and not while the other area is on screen.
        model.select(Bench.speaker.id)
        model.startRenaming(Bench.speaker)
        pulse.beat()
        model.stopRenaming()
        model.area = .speed
        pulse.beat()
        #expect(bench.looks == 2 && !model.isLooking)
        // The speaker leaves: it stands with those that are away, still picked, and comes back as what it was.
        model.area = .devices
        bench.set(.devices([Bench.router, Bench.mac]))
        bench.pass(3600)
        pulse.beat()
        await settle { model.total == 2 }
        #expect(model.absent.map(\.title) == ["kitchen"] && model.selection?.lastSeen != nil && model.actions.map(\.label) == ["Look again"])
        model.select(Bench.speaker.id)
        #expect(model.headline == Headline(title: "2 devices on this network.", detail: "None of them is new. 1 other is away."))
        model.query = "kitchen"
        #expect(model.devices.isEmpty && model.absent.count == 1)
        model.query = "router"
        #expect(model.absent.isEmpty)
        model.query = ""
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker]))
        pulse.beat()
        await settle { model.total == 3 }
        #expect(model.absent.isEmpty && model.devices.allSatisfy { !$0.isNew })
        // Forgotten while it is away, it is new when it comes back.
        bench.set(.devices([Bench.router, Bench.mac]))
        pulse.beat()
        await settle { model.absent.count == 1 }
        model.select(Bench.speaker.id)
        model.forget(Bench.speaker)
        #expect(model.absent.isEmpty && model.selection == nil && model.headline.title == "kitchen is forgotten.")
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker]))
        pulse.beat()
        await settle { model.total == 3 }
        #expect(model.devices.filter(\.isNew).map(\.title) == ["kitchen"])
        // A name given to one device does not take the mark off another.
        model.name(Bench.router, "Attic")
        #expect(model.devices.filter(\.isNew).map(\.title) == ["kitchen"])
        model.stop()
        context.revoke()
        #expect(context.isClear)
    }

    @Test func withoutRootAccessWhatIsMissingIsSaidAndTheLockIsRightThere() async throws {
        let bench = Bench(), host = ModuleHost(root: .off)
        let model = RadarModel(context: ModuleContext(host: host, directory: directory, pulse: Pulse()), world: bench.world, isLive: false)
        host.onUnlock = { host.setRoot(true) }
        bench.set(.devices([Device(mac: nil, ip: "10.0.0.1", kind: .router), Device(mac: nil, ip: "10.0.0.20", kind: .thisMac), Device(mac: nil, ip: "10.0.0.56", name: "kitchen", kind: .speaker)]))
        model.scan()
        await settle { model.total == 3 }
        #expect(model.isPartial && model.headline.title == "At least 3 devices on this network." && !model.headline.isAlert)
        // Nothing to hold a name or a fence against.
        model.bar(model.devices[2], true)
        model.name(model.devices[2], "Kitchen speaker")
        #expect(model.barredCount == 0 && model.devices[2].title == "kitchen")
        // One press opens the lock and looks again, now at everybody.
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker, Bench.guest]))
        try #require(model.headline.offer).run()
        await settle { model.total == 4 }
        #expect(!model.isPartial && model.headline == Headline(title: "4 devices on this network.", detail: "None of them is new."))

        bench.set(.unread)
        model.scan()
        await settle { model.look == .unread }
        #expect(model.headline.title == "Nobody answers." && model.headline.offer != nil && model.away.isEmpty)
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
        #expect(model.headline.detail == "2 of them are new.")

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

        // Two areas; what used to be a third is a switch on the scope now, and it is remembered.
        #expect(model.scopes.map(\.title) == ["Devices", "Speed"] && !model.settings.showsDetails)
        model.setDetails(true)
        #expect(model.settings.showsDetails)
        model.scope = "nonsense"
        #expect(model.area == .devices)
        model.copy(Bench.speaker.ip, as: "Address")
        #expect(bench.clipboard == ["10.0.0.56"] && model.headline == Headline(title: "Address copied.", detail: "10.0.0.56"))
        // The whole list goes along as a table: a line for each device that is listed, a headline first.
        model.copyList()
        let table = try #require(bench.clipboard.last).split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
        #expect(table.count == 5 && table[0] == ["Name", "Kind", "Address", "Hardware address", "Maker", "Model", "Announces", "Answers in"] && table.allSatisfy { $0.count == 8 })
        #expect(table.dropFirst().map { String($0[2]) } == model.devices.map(\.ip) && model.headline == Headline(title: "List copied.", detail: "4 devices, as a table to paste."))
        model.query = "kitchen"
        model.copyList()
        #expect(bench.clipboard.last?.split(separator: "\n").count == 2 && model.headline.detail == "1 device, as a table to paste.", "what is searched for is what is copied")
        model.query = ""
        #expect(model.commands(matching: "").contains { $0.title == "Copy the list of devices" })
        try #require(model.commands(matching: "").first).run()
        #expect(model.isLooking)
    }

    @Test func aDeviceIsPickedAskedLookedAtAndNamed() async throws {
        let bench = Bench(), (model, _) = model(bench)
        var speaker = Bench.speaker
        speaker.latency = 0.0042
        speaker.model = "Sonos One SL"
        speaker.offers = ["AirPlay", "Sonos"]
        bench.set(.devices([Bench.router, Bench.mac, speaker, Bench.guest]))
        model.scan()
        await settle { model.total == 4 }

        // What is picked takes the headline. Picking it again lets go of it.
        model.select(speaker.id)
        #expect(model.selection?.ip == "10.0.0.56" && model.headline == Headline(title: "kitchen", detail: "Speaker · answers in 4.2 ms\nAnnounces AirPlay, Sonos"))
        // What it announces and the model it says it is can be searched for like its name.
        for (query, hits) in [("airplay", ["10.0.0.56"]), ("one sl", ["10.0.0.56"]), ("printing", [])] {
            model.query = query
            #expect(model.devices.map(\.ip) == hits, "\(query)")
        }
        model.query = ""
        // Shut out, it says so on the first line. While that waits for root access, the line is
        // long and stands alone. No more than three things are listed.
        var barred = speaker
        barred.isBarred = true
        barred.offers = ["AirPlay", "Sonos", "Spotify Connect", "HomeKit"]
        #expect(RadarModel.facts(about: barred, isFenced: true) == "Speaker · answers in 4.2 ms · shut out\nAnnounces AirPlay, Sonos, Spotify Connect")
        #expect(RadarModel.facts(about: barred, isFenced: false) == "Speaker · answers in 4.2 ms · shut out once root access is on")
        var own = Bench.mac
        own.offers = ["AirPlay"]
        #expect(RadarModel.facts(about: own, isFenced: false) == "This Mac\nAnnounces AirPlay" && RadarModel.facts(about: Bench.guest, isFenced: false) == "keeps silent")
        model.select(Bench.guest.id)
        #expect(model.headline == Headline(title: "Private address, likely a phone", detail: "keeps silent"))
        model.select(Bench.guest.id)
        #expect(model.selection == nil && model.headline.title == "4 devices on this network.")

        // Five questions in a row; one of them stayed unanswered.
        model.select(speaker.id)
        model.ping(speaker)
        await settle { model.pinging?.isRunning == false }
        #expect(model.pinging?.answers == [0.004, 0.003, nil, 0.005, 0.0031])
        #expect(model.headline == Headline(title: "kitchen answers in 3.0 ms.", detail: "Between 3.0 ms and 5.0 ms, 1 of 5 lost."))
        bench.answers = [nil, nil, nil, nil, nil]
        model.ping(speaker)
        await settle { model.pinging?.isRunning == false && model.pinging?.answers.count == 5 }
        #expect(model.headline.title == "kitchen keeps silent.")
        // This Mac is not asked how far away it is.
        model.ping(Bench.mac)
        #expect(model.pinging?.device == speaker.id)

        // What a device announces can be opened before anybody looked closer: by the same doors,
        // and only those that lead somewhere from here.
        var sharing = Bench.guest
        sharing.offers = ["AirPlay", "Screen sharing", "File sharing", "File sharing (older Macs)", "Remote login", "NFS", "Printing"]
        #expect(model.doors(of: sharing).map(\.scheme) == ["ssh", "smb", "afp", "vnc"] && model.doors(of: speaker).isEmpty && model.doors(of: Bench.guest).isEmpty)
        #expect(model.doors(of: sharing).first?.address(on: sharing.ip)?.absoluteString == "ssh://10.0.0.9")

        // A closer look says what it offers, and what can be opened is opened where it lives.
        bench.offered = Service.known.filter { [80, 445].contains($0.port) }
        model.lookCloser(at: speaker)
        #expect(model.lookingCloser == [speaker.id])
        await settle { model.services[speaker.id] != nil }
        #expect(model.lookingCloser.isEmpty && model.headline == Headline(title: "kitchen offers 2 things.", detail: "Web page · File sharing"))
        model.open(try #require(model.services[speaker.id]?.last), on: speaker)
        #expect(bench.openedAddresses.map(\.absoluteString) == ["smb://10.0.0.56"])
        // From then on the look counts, not the announcement.
        #expect(model.doors(of: speaker).map(\.scheme) == ["http", "smb"])
        bench.offered = []
        model.lookCloser(at: Bench.guest)
        await settle { model.services[Bench.guest.id] != nil }
        #expect(model.headline.title == "Private address, likely a phone keeps every door shut.")

        // The name goes into the text field at the bottom: Return keeps it, Escape leaves it.
        model.query = "kit"
        model.startRenaming(speaker)
        #expect(model.query.isEmpty && model.prompt == "A name for kitchen" && model.headline.title == "What do you call it?")
        #expect(model.actions.map(\.label) == ["Keep the name"])
        model.query = "Kitchen speaker"
        #expect(model.search == "kit", "the search is left as it was")
        try #require(model.actions.first).run()
        #expect(model.selection?.title == "Kitchen speaker" && model.renaming == nil && model.query == "kit")
        model.query = "speaker"
        #expect(model.devices.map(\.title) == ["Kitchen speaker"], "found by its new name and by what it calls itself")
        model.query = "kitchen"
        #expect(model.devices.count == 1)
        model.query = ""
        model.startRenaming(speaker)
        model.query = "never mind"
        #expect(model.handle(.escape) && model.renaming == nil && model.selection?.title == "Kitchen speaker")
        // An empty name takes the name away again.
        model.startRenaming(speaker)
        model.query = "  "
        model.keepName()
        #expect(model.selection?.title == "kitchen")
    }

    @Test func theArrowKeysWalkThroughTheDevicesAndEscapeLetsGo() async {
        let bench = Bench(), (model, _) = model(bench)
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker, Bench.guest]))
        #expect(!model.handle(.down(extending: false)), "nothing to walk through yet")
        model.scan()
        await settle { model.total == 4 }
        #expect(model.actions.map(\.label) == ["Look again"])
        #expect(model.handle(.down(extending: false)) && model.selection?.ip == "10.0.0.1")
        // With a device picked, Return asks it and ⌘Return looks closer; looking again stays within reach.
        #expect(model.actions.map(\.label) == ["Look again", "Look closer at Router Works device", "Ping Router Works device"])
        #expect(model.actions.map(\.role) == [.leading, .secondary, .primary])
        model.actions[2].run()
        await settle { model.pinging?.isRunning == false }
        #expect(model.pinging?.device == Bench.router.id && model.headline.title.hasPrefix("Router Works device answers in"))
        model.actions[1].run()
        await settle { model.services[Bench.router.id] != nil }
        #expect(model.handle(.down(extending: false)) && model.handle(.down(extending: false)) && model.selection?.ip == "10.0.0.56")
        #expect(model.handle(.down(extending: false)) && model.handle(.down(extending: false)) && model.selection?.ip == "10.0.0.9", "the end is the end")
        #expect(model.handle(.up(extending: false)) && model.selection?.ip == "10.0.0.56")
        // Escape lets go of what is picked, and only then is it the panel's.
        #expect(model.handle(.escape) && model.selection == nil && !model.handle(.escape))
        #expect(model.handle(.up(extending: false)) && model.selection?.ip == "10.0.0.9", "upward starts at the end")
        // A device that is gone at the next look is not picked any more.
        model.forget(Bench.guest)
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker]))
        bench.pass(400)
        model.scan()
        await settle { model.total == 3 }
        #expect(model.selection == nil)
        // In the other area the keys are not the devices'.
        model.area = .speed
        #expect(!model.handle(.down(extending: false)))
    }

    @Test func aDeviceIsShutOutByAllItsAddressesAndLetInAgain() async throws {
        let bench = Bench(), pulse = Pulse()
        let context = ModuleContext(host: ModuleHost(root: .on), directory: directory, pulse: pulse)
        let model = RadarModel(context: context, world: bench.world, isLive: false)
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker, Bench.guest]))
        bench.tables = RadarReply(neighbors: [Neighbor(ip: "10.0.0.56", mac: Bench.speaker.id, interface: "en0"), Neighbor(ip: "10.0.0.9", mac: Bench.guest.id, interface: "en0"),
                                              Neighbor(ip: "10.0.0.20", mac: Bench.mac.id, interface: "en0", isOwn: true)],
                                  others: [Neighbor(ip: "fe80::1c2d:3eff:fe4f:5a6b", mac: Bench.speaker.id, interface: "en0")])
        model.scan()
        await settle { model.total == 4 }

        // The router and this Mac are never shut out.
        model.bar(Bench.router, true)
        model.bar(Bench.mac, true)
        #expect(model.barredCount == 0 && bench.fences.isEmpty && model.states.isEmpty)

        model.bar(Bench.speaker, true)
        await settle { model.isFenced }
        // Both kinds of address the speaker has, and nobody else's.
        #expect(bench.fences == [[Barred(address: "10.0.0.56", interface: "en0"), Barred(address: "fe80::1c2d:3eff:fe4f:5a6b", interface: "en0")]])
        #expect(model.devices.first { $0.id == Bench.speaker.id }?.isBarred == true && model.headline.title == "kitchen is shut out.")
        #expect(model.states.map(\.title) == ["1 device shut out"] && bench.openLines == 1)
        #expect(context.notes.contains { $0.contains("shut out") }, "what runs while a device is shut out is on the ledger")

        // The same addresses again are not sent again; a new address is.
        pulse.beat()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(bench.fences.count == 1)
        bench.tables?.neighbors.append(Neighbor(ip: "10.0.0.77", mac: Bench.speaker.id, interface: "en0"))
        pulse.beat()
        await settle { bench.fences.count == 2 }
        #expect(bench.fences.last?.map(\.address) == ["10.0.0.56", "10.0.0.77", "fe80::1c2d:3eff:fe4f:5a6b"])

        // The helper takes the fence down on its own: said plainly, and the mark stays.
        bench.loseLine()
        await settle { !model.isFenced }
        #expect(model.headline.title == "The fence is down." && model.barredCount == 1 && model.states.isEmpty)
        // The next look at the tables puts it up again.
        pulse.beat()
        await settle { model.isFenced }

        // Let in again: no fence, no line, no clock.
        model.bar(Bench.speaker, false)
        await settle { !model.isFenced && bench.openLines == 0 }
        #expect(model.barredCount == 0 && model.headline.title == "kitchen is let in again." && !context.notes.contains { $0.contains("shut out") })
    }

    @Test func withoutRootAccessTheMarkWaitsAndSwitchingTheModuleOffTakesTheFenceDown() async {
        let bench = Bench(), (waiting, _) = model(bench, root: .off)
        bench.set(.devices([Bench.router, Bench.mac, Bench.speaker]))
        bench.tables = RadarReply(neighbors: [Neighbor(ip: "10.0.0.56", mac: Bench.speaker.id, interface: "en0")])
        waiting.scan()
        await settle { waiting.total == 3 }
        waiting.bar(Bench.speaker, true)
        await settle { waiting.headline.isAlert }
        #expect(waiting.headline.title == "Shutting a device out takes root access." && waiting.headline.offer?.title == "Unlock root access")
        #expect(!waiting.isFenced && waiting.barredCount == 1 && bench.fences.isEmpty)

        // The filter refuses the rule: said as what it is, and nothing is left open or half done.
        let (stubborn, _) = model(bench, root: .on)
        bench.refuses = true
        stubborn.scan()
        await settle { stubborn.total == 3 }
        stubborn.bar(Bench.speaker, true)
        await settle { stubborn.headline.isAlert }
        #expect(stubborn.headline.title == "kitchen could not be shut out." && !stubborn.isFenced && bench.openLines == 0)

        // Shut out and then the module is switched off: the line goes, and the fence with it.
        bench.refuses = false
        let (model, context) = model(bench, root: .on)
        model.scan()
        await settle { model.total == 3 }
        model.bar(Bench.speaker, true)
        await settle { model.isFenced }
        model.stop()
        context.revoke()
        #expect(!model.isFenced && bench.openLines == 0 && context.isClear)
        // The chip in the header lets everybody in at once.
        let (again, _) = self.model(bench, root: .on)
        again.scan()
        await settle { again.total == 3 }
        again.bar(Bench.speaker, true)
        await settle { again.isFenced }
        again.states.first?.end()
        await settle { !again.isFenced }
        #expect(again.barredCount == 0 && again.devices.allSatisfy { !$0.isBarred })
    }

    @Test func theScopePutsEveryDeviceWhereItsAnswerSaysItIs() {
        // Ten times slower is one ring further out; what keeps silent sits on the rim.
        let one = ScopeView.distance(for: 0.001), ten = ScopeView.distance(for: 0.01), hundred = ScopeView.distance(for: 0.1)
        #expect(abs(one - 0.4) < 0.001 && abs(ten - 0.64) < 0.001 && abs(hundred - 0.88) < 0.001 && ScopeView.distance(for: nil) == 1)
        // Never on top of this Mac in the middle, never beyond the last ring.
        #expect(ScopeView.distance(for: 0) == 0.37 && ScopeView.distance(for: 0.00001) == 0.37 && ScopeView.distance(for: 30) == 0.9)
        // The router at twelve o'clock, the rest clockwise in their order; this Mac is the middle and has no place.
        let places = ScopeView.places(for: [Bench.router, Bench.mac, Bench.speaker, Bench.guest])
        #expect(places.map(\.device.ip) == ["10.0.0.1", "10.0.0.56", "10.0.0.9"] && places.map(\.turn) == [0, 1.0 / 3, 2.0 / 3])
        #expect(ScopeView.places(for: [Bench.mac]).isEmpty)
        // The dots shrink as they come close to each other, and only then.
        func dot(_ count: Int, _ distance: Double) -> CGFloat { ScopeView.dot(for: (0..<count).map { (Double($0) / Double(count), distance) }, reach: 86) }
        #expect(dot(0, 1) == 26 && dot(1, 0.37) == 26 && dot(8, 0.5) == 26 && dot(14, 0.5) == 18 && dot(14, 1) == 26 && dot(30, 1) == 14 && dot(120, 1) == 10)
        // A ring's word stands where no dot sits on it, and is left out where there is no such place.
        let crowd = (0..<8).map { (turn: Double($0) / 8, distance: 0.34) }
        let turn = ScopeView.labelTurns(onRings: [0.34], among: crowd, reach: 100, clearance: 10)[0]
        #expect(turn.map { abs(($0 * 8).rounded() - $0 * 8) > 0.3 } == true, "between two dots, not on one")
        #expect(ScopeView.labelTurns(onRings: [0.34], among: (0..<72).map { (turn: Double($0) / 72, distance: 0.34) }, reach: 100, clearance: 12) == [nil])
        #expect(ScopeView.labelTurns(onRings: [0.61], among: [], reach: 100, clearance: 12) == [0])
        // Nor do two words sit on each other where the rings lie close.
        #expect(ScopeView.labelTurns(onRings: [0.4, 0.64], among: [], reach: 86, clearance: 12) == [0, 0])
        let near = ScopeView.labelTurns(onRings: [0.4, 0.45], among: [], reach: 86, clearance: 12)
        #expect(near[0] == 0 && near[1].map { $0 > 0 } == true)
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
        #expect(model.states.map(\.title) == ["Speed test"] && model.actions.map(\.label) == ["Call the measurement off"])
        // What goes through the line is what the dial shows.
        pulse.beat()
        bench.move(received: 8_000_000, sent: 1_000_000)
        try? await Task.sleep(for: .milliseconds(40))
        pulse.beat()
        guard case .measuring(let down, let up) = model.phase else { Issue.record("not measuring"); return }
        #expect(down > up && down > 100_000_000 && model.headline.title == "Measuring the way down.")
        // The run is kept look by look, and the router is asked meanwhile, every other look.
        #expect(model.live.down == [down] && model.live.up == [up] && model.live.isSending == false && model.live.link?.standard == "Wi-Fi 6")
        bench.move(received: 100_000, sent: 9_000_000)
        try? await Task.sleep(for: .milliseconds(40))
        pulse.beat()
        await settle { model.live.asked == 1 && model.live.routerBusy.count == 1 }
        #expect(model.live.down.count == 2 && model.live.isSending == true && model.headline.title == "Measuring the way up." && model.live.routerBusy == [2])
        bench.routerAnswer = nil
        for _ in 0..<2 {
            try? await Task.sleep(for: .milliseconds(30))
            pulse.beat()
        }
        await settle { model.live.lost == 1 }
        #expect(model.live.asked == 2 && model.live.down.count == 4)
        // A second request while one runs is not a second measurement.
        model.measure()
        #expect(bench.measurements == 1)

        bench.report(SpeedResult(date: Date(timeIntervalSince1970: 1_797_768_612), down: 281_700_000, up: 74_900_000, latency: 56, responsiveness: 210, megabytes: 334, interface: "en0"))
        await settle { !model.isMeasuring }
        #expect(model.speed?.down == 281_700_000 && model.headline.title == "A good line." && model.states.isEmpty)
        // What only this Mac saw is part of the result: its link, its router, and the run itself.
        #expect(model.speed?.link?.rate == 1_200_000_000 && model.speed?.trace?.down.count == 4)
        #expect(model.speed?.router == RouterProbe(idle: nil, loaded: Spread([2]), asked: 2, lost: 1))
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
        #expect(model.headline == Headline(title: "A fast line.", detail: "Delivers about what it usually does."))
        model.measure()
        await settle { bench.isWaiting }
        bench.report(SpeedResult(date: Date(timeIntervalSince1970: 1_797_768_612), down: 150_000_000, up: 70_000_000))
        await settle { !model.isMeasuring }
        #expect(model.headline == Headline(title: "A fast line.", detail: "50 % below what it usually delivers."))
        #expect(Speed.number(4_260_000) == "4.3" && Speed.number(281_700_000) == "282")
        // Every tenfold takes the same stretch of the dial, whatever the line.
        let ten = SpeedScale.share(of: 10, top: 1000), hundred = SpeedScale.share(of: 100, top: 1000)
        #expect(abs((hundred - ten) - (ten - SpeedScale.share(of: 1, top: 1000))) < 0.0001 && SpeedScale.share(of: 1000, top: 1000) == 1)
        #expect(SpeedScale.share(of: 0, top: 1000) == 0 && SpeedScale.share(of: 0.5, top: 1000) == 0.02 && SpeedScale.share(of: 9000, top: 1000) == 1)
        #expect(SpeedScale.top(for: 320) == 1000 && SpeedScale.top(for: 2400) == 10_000 && SpeedScale.label(100) == "100" && SpeedScale.label(1000) == "1G")
        #expect(Age.text(Date(timeIntervalSince1970: 0), now: Date(timeIntervalSince1970: 30)) == "just now" && Age.text(Date(timeIntervalSince1970: 0), now: Date(timeIntervalSince1970: 7300)) == "2 h ago")
    }
}
