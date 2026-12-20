import Foundation
import Testing
@testable import RadarCore

struct NeighborTests {
    private let table = """
    ? (10.0.0.1) at 44:df:65:1:2:3 on en0 ifscope [ethernet]
    ? (10.0.0.20) at ae:22:90:aa:bb:cc on en0 ifscope permanent [ethernet]
    ? (10.0.0.56) at 28:24:ff:0:0:9 on en0 ifscope [ethernet]
    ? (10.0.0.77) at (incomplete) on en0 ifscope [ethernet]
    ? (10.0.0.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]
    ? (224.0.0.251) at 1:0:5e:0:0:fb on en0 ifscope permanent [ethernet]
    ? (192.168.64.3) at 52:54:0:12:34:56 on bridge100 ifscope [bridge]
    nonsense line
    """

    @Test func theNeighbourTableIsReadAndOnlySingleDevicesCount() {
        let neighbors = Neighbors.parse(table)
        #expect(neighbors == [
            Neighbor(ip: "10.0.0.1", mac: "44:df:65:01:02:03", interface: "en0"),
            Neighbor(ip: "10.0.0.20", mac: "ae:22:90:aa:bb:cc", interface: "en0", isOwn: true),
            Neighbor(ip: "10.0.0.56", mac: "28:24:ff:00:00:09", interface: "en0"),
            Neighbor(ip: "192.168.64.3", mac: "52:54:00:12:34:56", interface: "bridge100"),
        ])
        // The second digit tells a made-up address from one a maker assigned.
        #expect(neighbors.map(\.hasPrivateAddress) == [false, true, false, true])
        #expect(Neighbors.parse("").isEmpty)
        #expect(Neighbors.isHost("10.0.0.1") && !Neighbors.isHost("224.0.0.251") && !Neighbors.isHost("0.0.0.0") && !Neighbors.isHost("10.0.0") && !Neighbors.isHost("a.b.c.d"))
    }

    @Test func aNetworkOfHomeSizeIsKnockedOnAndALargeOneIsNot() {
        let home = Link(interface: "en0", address: "10.0.0.20", prefix: 24, gateway: "10.0.0.1")
        #expect(home.hosts.count == 253 && home.hosts.first == "10.0.0.1" && home.hosts.last == "10.0.0.254" && !home.hosts.contains("10.0.0.20"))
        #expect(Link(interface: "en0", address: "192.168.5.130", prefix: 26, gateway: nil).hosts.count == 61)
        #expect(Link(interface: "en0", address: "172.16.4.9", prefix: 22, gateway: nil).hosts.count == 1021)
        // A company network, a point-to-point link, nonsense: nobody is knocked on.
        #expect(Link(interface: "en0", address: "10.20.30.40", prefix: 16, gateway: nil).hosts.isEmpty)
        #expect(Link(interface: "utun3", address: "10.0.0.2", prefix: 32, gateway: nil).hosts.isEmpty)
        #expect(Link(interface: "en0", address: "not an address", prefix: 24, gateway: nil).hosts.isEmpty)
        #expect(Link.field("gateway", in: "   route to: default\n    gateway: 10.0.0.1\n  interface: en0\n") == "10.0.0.1")
        #expect(Link.field("interface", in: "   route to: default\n    gateway: 10.0.0.1\n  interface: en0\n") == "en0" && Link.field("gateway", in: "") == nil)
    }
}

struct ProbeTests {
    @Test func whatADeviceAnnouncesIsReducedToPlainText() {
        let answer = "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nSERVER: Linux UPnP/1.0 Sonos/80.1-55014 (ZPS9)\r\nST: upnp:rootdevice\r\n\r\n"
        #expect(Probes.server(in: answer) == "Linux UPnP/1.0 Sonos/80.1-55014 (ZPS9)")
        #expect(Probes.server(in: "HTTP/1.1 200 OK\r\nserver:   Roku/12.5 UPnP/1.0\r\n") == "Roku/12.5 UPnP/1.0")
        // Text from a stranger: control characters go, and so does anything beyond a line's length.
        #expect(Probes.server(in: "SERVER: Evil\u{1B}[31m TV\u{07}\r\n") == "Evil[31m TV")
        #expect(Probes.server(in: "SERVER: " + String(repeating: "x", count: 500))?.count == 120)
        #expect(Probes.server(in: "HTTP/1.1 200 OK\r\nST: upnp:rootdevice\r\n") == nil && Probes.server(in: "SERVER:   \r\n") == nil)
    }

    @Test func hostNamesAreShownTheWayAPersonSaysThem() {
        #expect(Probes.tidy("living-room.local.") == "living-room" && Probes.tidy("Noras-MacBook-Pro.local") == "Noras-MacBook-Pro")
        #expect(Probes.tidy("nas.fritz.box") == "nas" && Probes.tidy("printer.lan") == "printer" && Probes.tidy("büro-drucker.local") == "büro-drucker")
        // An address that comes back as its own name is no name, and neither is markup.
        #expect(Probes.tidy("10.0.0.56") == nil && Probes.tidy("") == nil && Probes.tidy(".local") == nil)
        #expect(Probes.tidy("<script>.local") == nil && Probes.tidy(String(repeating: "a", count: 80)) == nil)
    }

    @Test func knockingOnAddressesThatMakeNoSenseDoesNothing() {
        Probes.knock(on: ["not an address", "", "999.1.1.1"])
        #expect(Probes.names(of: ["not an address"], waiting: 0.2).isEmpty)
    }
}

struct DeviceTests {
    @Test func aDeviceIsGuessedFromWhatItSaysAboutItself() {
        func guess(_ clues: String?..., gateway: Bool = false, own: Bool = false, hidden: Bool = false) -> DeviceKind {
            DeviceKind.guess(from: clues, isGateway: gateway, isOwn: own, hasPrivateAddress: hidden)
        }
        #expect(guess("anything", own: true) == .thisMac && guess("Sonos", gateway: true) == .router)
        #expect(guess(nil, nil, "Linux UPnP/1.0 Sonos/80.1") == .speaker && guess("Living-Room-AppleTV") == .tv)
        #expect(guess("HP-LaserJet-M404") == .printer && guess("DiskStation") == .storage && guess(nil, "Espressif Inc.") == .home)
        #expect(guess("Noras-iPhone", hidden: true) == .phone && guess("Annas-MacBook-Air") == .laptop && guess("office-nas") == .storage)
        #expect(guess("iMac-Studio") == .computer && guess("Annas-Apple-Watch", hidden: true) == .watch && guess("proxmox-01") == .server)
        #expect(guess("USW-Lite-8") == .networkSwitch && guess("core-switch") == .networkSwitch && guess("Nintendo-Switch") == .console)
        #expect(guess("garage-camera") == .camera && guess("raspberrypi") == .server && guess("UAP-AC-Pro") == .router)
        #expect(guess("Hanspeter") == .unknown && guess("garden-shed") == .unknown, "parts of words give nothing away")
        // Nothing to go by: a made-up address is at least a hint, otherwise it stays unknown.
        #expect(guess(nil, nil, nil, hidden: true) == .hidden && guess(nil, "Some Maker Ltd.") == .unknown)
        #expect(DeviceKind.hidden.symbol == "iphone" && DeviceKind.router.title == "Router or access point" && DeviceKind.watch.symbol == "applewatch")
        #expect(Device(mac: "a", ip: "b", name: "den", vendor: "Maker").title == "den" && Device(mac: "a", ip: "b", vendor: "Maker").title == "Maker device")
        #expect(Device(mac: "a", ip: "b", kind: .printer).title == "Printer")
    }

    @Test func makersAreLookedUpInAListThatIsAlreadyOnTheMac() throws {
        #expect(Vendors.entry(in: "A4B1C1 Apple, Inc.")?.maker == "Apple, Inc." && Vendors.entry(in: "A4B1C1 Apple, Inc.")?.prefix == "A4B1C1")
        let wireshark = try #require(Vendors.entry(in: "00:1B:63\tApple\tApple, Inc."))
        #expect(wireshark.prefix == "001B63" && wireshark.maker == "Apple, Inc.")
        // Comments, longer prefixes and broken lines are passed over.
        for line in ["# comment", "00:55:DA:00:00:00/28\tIEEE\tIEEE Registration", "A4B1C1", "ZZZZZZ Nobody", ""] { #expect(Vendors.entry(in: line) == nil) }

        let folder = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = folder.appending(path: "prefixes")
        try "# makers\n44DF65 Router Works\n2824FF Speaker Co.\nB827EB Raspberry Pi Foundation\n".write(to: list, atomically: true, encoding: .utf8)
        let found = Vendors.lookup(["44:df:65:01:02:03", "28:24:ff:00:00:09", "28:24:ff:11:11:11", "aa:bb:cc:dd:ee:ff"], in: ["/nowhere", list.path])
        #expect(found == ["44:df:65:01:02:03": "Router Works", "28:24:ff:00:00:09": "Speaker Co.", "28:24:ff:11:11:11": "Speaker Co."])
        // No list on this Mac: devices simply have no maker.
        #expect(Vendors.lookup(["44:df:65:01:02:03"], in: ["/nowhere"]).isEmpty && Vendors.lookup([], in: [list.path]).isEmpty)
    }

    @Test func aNewDeviceStandsOutFromTheSecondLookOn() {
        var known = Acquaintances()
        let router = Device(mac: "44:df:65:01:02:03", ip: "10.0.0.1", kind: .router), mac = Device(mac: "ae:22:90:aa:bb:cc", ip: "10.0.0.20", kind: .thisMac)
        let day = Date(timeIntervalSince1970: 1_797_768_612)
        // The very first look: everything would be new, which says nothing.
        #expect(known.meet([router, mac], at: day).allSatisfy { !$0.isNew } && known.firstSeen.count == 2)
        let guest = Device(mac: "28:24:ff:00:00:09", ip: "10.0.0.56")
        let second = known.meet([router, mac, guest], at: day.addingTimeInterval(3600))
        #expect(second.map(\.isNew) == [false, false, true] && known.firstSeen[guest.mac] == day.addingTimeInterval(3600))
        #expect(known.meet([router, guest], at: day.addingTimeInterval(7200)).allSatisfy { !$0.isNew })
        #expect(known.firstSeen[router.mac] == day, "the first time stays the first time")
    }
}

struct RadarTests {
    private func world(link: Link?) -> (Radar.World, () -> [[String]]) {
        final class Log: @unchecked Sendable { var knocks: [[String]] = [] }
        let log = Log()
        var world = Radar.World()
        world.link = { link }
        world.knock = { log.knocks.append($0) }
        world.wait = { _ in }
        world.neighbors = {
            [Neighbor(ip: "10.0.0.56", mac: "28:24:ff:00:00:09", interface: "en0"), Neighbor(ip: "10.0.0.20", mac: "ae:22:90:aa:bb:cc", interface: "en0", isOwn: true),
             Neighbor(ip: "10.0.0.1", mac: "44:df:65:01:02:03", interface: "en0"), Neighbor(ip: "10.0.0.9", mac: "ce:11:22:33:44:55", interface: "en0"),
             // The same device under a second address, and one on another interface.
             Neighbor(ip: "10.0.0.57", mac: "28:24:ff:00:00:09", interface: "en0"), Neighbor(ip: "192.168.64.3", mac: "52:54:00:12:34:56", interface: "bridge100")]
        }
        world.names = { ips in ips.contains("10.0.0.56") ? ["10.0.0.56": "kitchen"] : [:] }
        world.announcements = { ["10.0.0.56": "Linux UPnP/1.0 Sonos/80.1"] }
        world.vendors = { macs in Dictionary(uniqueKeysWithValues: macs.filter { $0.hasPrefix("44") }.map { ($0, "Router Works") }) }
        world.ask = { _ in }
        return (world, { log.knocks })
    }

    @Test func aLookPutsTogetherWhatTheNetworkShows() throws {
        let (world, knocks) = world(link: Link(interface: "en0", address: "10.0.0.20", prefix: 24, gateway: "10.0.0.1"))
        guard case .devices(let devices) = Radar.scan(world) else {
            Issue.record("the look came back without devices")
            return
        }
        #expect(knocks().count == 1 && knocks()[0].count == 253)
        // The router first, then this Mac, then the rest by address; one entry per device.
        #expect(devices.map(\.ip) == ["10.0.0.1", "10.0.0.20", "10.0.0.9", "10.0.0.56"])
        #expect(devices.map(\.kind) == [.router, .thisMac, .hidden, .speaker])
        #expect(devices[0].vendor == "Router Works" && devices[3].name == "kitchen" && devices[3].announcement == "Linux UPnP/1.0 Sonos/80.1")
        // A made-up address has no maker to look up.
        #expect(devices[2].vendor == nil)
    }

    @Test func withoutANetworkOrWithoutPermissionThereIsNothingToShow() {
        let (offline, knocks) = world(link: nil)
        #expect(Radar.scan(offline) == .offline && knocks().isEmpty)
        // macOS hands an app that may not look an empty table, without saying why.
        var (blocked, _) = world(link: Link(interface: "en0", address: "10.0.0.20", prefix: 24, gateway: "10.0.0.1"))
        final class Asked: @unchecked Sendable { var addresses: [String] = [] }
        let asked = Asked()
        blocked.neighbors = { [] }
        blocked.ask = { asked.addresses.append($0) }
        // The question is put through the router's address, which is the one sure to be local.
        #expect(Radar.scan(blocked) == .blocked && asked.addresses == ["10.0.0.1"])
    }
}

/// Looks at the network this Mac is really on. Sends a datagram to every address of a home-sized
/// network, which is why it only runs when asked for.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FORCEQUITTER_SYSTEM_TESTS"] != nil))
struct RealNetworkTests {
    @Test func theRealNetworkAnswersOrMacOSSaysNo() throws {
        let link = try #require(Link.current(), "this Mac is on no network")
        let start = Date(), look = Radar.scan()
        print("Link \(link.interface) /\(link.prefix), \(link.hosts.count) other addresses. Looked for \(String(format: "%.1f", Date().timeIntervalSince(start))) s.")
        // The test runner is a program of its own to macOS and usually may not look.
        guard case .devices(let devices) = look else { return print("Result: \(look)") }
        for device in devices {
            // Kinds and what could be found out, not the addresses themselves.
            print(" ", device.kind.rawValue, device.name == nil ? "no name" : "named", device.vendor ?? "no maker", device.announcement == nil ? "" : "announces itself")
        }
        #expect(devices.contains { $0.kind == .thisMac })
        if link.gateway != nil { #expect(devices.first?.kind == .router) }
    }
}
