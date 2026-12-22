import Foundation
import ForcequitterKit
import Testing
import TestSupport
@testable import RadarCore

struct NeighborTests {
    private let reach = """
    Neighbor                Linklayer Address Expire(O) Expire(I)          Netif Refs Prbs
    10.0.0.1                44:df:65:1:2:3    (none)    (none)               en0
    10.0.0.1                44:df:65:1:2:3    expired   expired              en0    1
    10.0.0.20               ae:22:90:aa:bb:cc (none)    (none)               en0
    10.0.0.56               28:24:ff:0:0:9    1m21s     58s                  en0    1
    10.0.0.77               ce:11:22:33:44:55 12s       expired              en0    1
    10.0.0.78               (incomplete)      expired   expired              en0    1
    224.0.0.251             1:0:5e:0:0:fb     (none)    expired              en0
    nonsense line
    """

    /// One entry as the kernel lays it out: the header, the address, the hardware address.
    private static func entry(_ ip: [UInt8], _ mac: [UInt8], flags: Int32, interface: UInt16 = UInt16(if_nametoindex("lo0"))) -> [UInt8] {
        var header = rt_msghdr()
        header.rtm_flags = flags
        let address: [UInt8] = [16, UInt8(AF_INET), 0, 0] + ip + [UInt8](repeating: 0, count: 8)
        let link: [UInt8] = [20, UInt8(AF_LINK), UInt8(interface & 0xFF), UInt8(interface >> 8), 6, 0, UInt8(mac.count), 0] + mac + [UInt8](repeating: 0, count: 12 - mac.count)
        header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + address.count + link.count)
        return withUnsafeBytes(of: header, Array.init) + address + link
    }

    private let others = """
    Neighbor                                Linklayer Address  Netif Expire    St Flgs Prbs
    fe80::1c2d:3eff:fe4f:5a6b%en0           44:df:65:1:2:3       en0 23h59m58s S  R
    2a02:1210:1234:5600:8c2:1ff:fe00:9      28:24:ff:0:0:9       en0 23h58m12s S
    fe80::aede:48ff:fe00:1122%en5           ae:de:48:0:11:22     en5 permanent R
    ff02::fb%en0                            33:33:0:0:0:fb       en0 permanent R
    fe80::9%en0                             (incomplete)         en0 expired   N
    nonsense
    """

    @Test func aListOfDevicesBecomesATableThatKeepsItsColumns() {
        var named = Device(mac: "aa:bb:cc:00:00:01", ip: "10.0.0.5", name: "attic\tnas\nbox", vendor: "Northwind", kind: .unknown, latency: 0.00062, model: "DS-9",
                           offers: ["File sharing", "Time Machine"])
        named.label = "Attic NAS"
        let silent = Device(mac: "aa:bb:cc:00:00:02", ip: "10.0.0.6", name: "odd\tname")
        let lines = [named, silent].table.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        #expect(lines.count == 3 && lines[0] == ["Name", "Kind", "Address", "Hardware address", "Maker", "Model", "Announces", "Answers in"])
        #expect(lines[1] == ["Attic NAS", named.kind.title, "10.0.0.5", "aa:bb:cc:00:00:01", "Northwind", "DS-9", "File sharing, Time Machine", "0.6 ms"])
        // A tab inside a name does not move what follows it into the wrong column, and silence is said.
        #expect(lines[2] == ["odd name", silent.kind.title, "10.0.0.6", "aa:bb:cc:00:00:02", "", "", "", "silent"])
        #expect([Device]().table == "Name\tKind\tAddress\tHardware address\tMaker\tModel\tAnnounces\tAnswers in")
        // A device can call itself anything. In a spreadsheet its name stays a name.
        let sly = [Device(mac: "aa:bb:cc:00:00:03", ip: "10.0.0.7", name: "=HYPERLINK(\"http://example.com\")", vendor: "@home", model: "+1", offers: ["-x"]),
                   Device(mac: "aa:bb:cc:00:00:04", ip: "10.0.0.8", name: "a=b", vendor: "x@y")]
        let cells = sly.table.split(separator: "\n").dropFirst().map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        #expect(cells[0][0] == "'=HYPERLINK(\"http://example.com\")" && cells[0][4] == "'@home" && cells[0][5] == "'+1" && cells[0][6] == "'-x")
        #expect(cells[1][0] == "a=b" && cells[1][4] == "x@y" && cells[1][2] == "10.0.0.8", "only what starts like a formula is marked")
    }

    @Test func theNewerAddressesOfADeviceAreReadTheSameWay() {
        let neighbors = Neighbors.parseOthers(others)
        #expect(neighbors.map(\.ip) == ["fe80::1c2d:3eff:fe4f:5a6b", "2a02:1210:1234:5600:8c2:1ff:fe00:9", "fe80::aede:48ff:fe00:1122"])
        #expect(neighbors.map(\.mac) == ["44:df:65:01:02:03", "28:24:ff:00:00:09", "ae:de:48:00:11:22"] && neighbors.map(\.interface) == ["en0", "en0", "en5"])
        #expect(neighbors.map(\.isOwn) == [false, false, true] && Neighbors.parseOthers("").isEmpty)
    }

    @Test func theKernelsTableIsReadAndOnlySingleDevicesCount() {
        let router = Self.entry([10, 0, 0, 1], [0x44, 0xDF, 0x65, 1, 2, 3], flags: RTF_STATIC), own = Self.entry([10, 0, 0, 20], [0xAE, 0x22, 0x90, 0xAA, 0xBB, 0xCC], flags: RTF_LOCAL)
        let table = router + own + Self.entry([10, 0, 0, 56], [0x28, 0x24, 0xFF, 0, 0, 9], flags: 0)
            // Everybody at once, a group, one that never answered, one on an interface that is gone.
            + Self.entry([10, 0, 0, 255], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF], flags: 0) + Self.entry([224, 0, 0, 251], [1, 0, 0x5E, 0, 0, 0xFB], flags: 0)
            + Self.entry([10, 0, 0, 77], [], flags: 0) + Self.entry([10, 0, 0, 78], [0x28, 0x24, 0xFF, 0, 0, 10], flags: 0, interface: 0xFFF0)
        // The router's entry is pinned and never expires. That does not make it this Mac.
        #expect(Neighbors.entries(in: table) == [
            Neighbor(ip: "10.0.0.1", mac: "44:df:65:01:02:03", interface: "lo0"),
            Neighbor(ip: "10.0.0.20", mac: "ae:22:90:aa:bb:cc", interface: "lo0", isOwn: true),
            Neighbor(ip: "10.0.0.56", mac: "28:24:ff:00:00:09", interface: "lo0"),
        ])
        // All an app gets to see of it on macOS 27: the router, with an address that is none.
        #expect(Neighbors.entries(in: Self.entry([10, 0, 0, 1], [2, 0, 0, 0, 0, 0], flags: RTF_STATIC)).isEmpty)
        // Cut short anywhere, it is read up to there and no further.
        for length in 0...table.count { #expect(Neighbors.entries(in: Array(table.prefix(length))).count <= 3) }
        // The second digit tells a made-up address from one a maker assigned.
        #expect(["44:df:65:01:02:03", "ae:22:90:aa:bb:cc", "28:24:ff:00:00:09", "52:54:00:12:34:56", ""].map(Neighbor.isPrivate) == [false, true, false, true, false])
        #expect(Neighbors.isHost("10.0.0.1") && !Neighbors.isHost("224.0.0.251") && !Neighbors.isHost("0.0.0.0") && !Neighbors.isHost("10.0.0") && !Neighbors.isHost("a.b.c.d"))
    }

    @Test func whoHasFallenSilentIsToldByWhatWasHeardLast() {
        // Nothing heard of any more, whatever was sent there; one entry that is alive is enough.
        #expect(Neighbors.parseQuiet(reach) == ["10.0.0.77", "10.0.0.78"] && Neighbors.parseQuiet("").isEmpty)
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
        #expect(second.map(\.isNew) == [false, false, true] && known.firstSeen["28:24:ff:00:00:09"] == day.addingTimeInterval(3600))
        #expect(known.meet([router, guest], at: day.addingTimeInterval(7200)).allSatisfy { !$0.isNew })
        #expect(known.firstSeen["44:df:65:01:02:03"] == day, "the first time stays the first time")
        // Another network, looked at for the first time: again nothing is marked, however much is new there.
        let elsewhere = Device(mac: "44:df:65:0a:0b:0c", ip: "192.168.1.1", kind: .router), stranger = Device(mac: "28:24:ff:00:00:10", ip: "192.168.1.9")
        #expect(known.meet([elsewhere, stranger], at: day.addingTimeInterval(9000)).allSatisfy { !$0.isNew })
        #expect(known.meet([elsewhere, stranger, Device(mac: "28:24:ff:00:00:11", ip: "192.168.1.10")], at: day.addingTimeInterval(9100)).map(\.isNew) == [false, false, true])
        // Without a hardware address nobody can say whether it was here before, and nothing is kept.
        let before = known
        #expect(known.meet([Device(mac: nil, ip: "10.0.0.30")], at: day.addingTimeInterval(9200)) == [Device(mac: nil, ip: "10.0.0.30")] && known == before)
    }

    @Test func whoLeftIsAwayAndNotForgotten() throws {
        var known = Acquaintances()
        let router = Device(mac: "44:df:65:01:02:03", ip: "10.0.0.1", kind: .router), own = Device(mac: "ae:22:90:aa:bb:cc", ip: "10.0.0.20", kind: .thisMac)
        let speaker = Device(mac: "28:24:ff:00:00:09", ip: "10.0.0.56", name: "kitchen", vendor: "Speaker Co.", kind: .speaker, model: "One")
        let phone = Device(mac: "ce:11:22:33:44:55", ip: "10.0.0.9", kind: .hidden)
        let day = Date(timeIntervalSince1970: 1_797_768_612), hour: TimeInterval = 3600
        let all = known.meet([router, own, speaker, phone], at: day)
        #expect(known.away(from: all, at: day).isEmpty)
        _ = known.meet([router, own, phone], at: day.addingTimeInterval(hour))
        known.name("28:24:ff:00:00:09", "Kitchen speaker")
        known.bar("28:24:ff:00:00:09", true)
        let now = known.meet([router, own], at: day.addingTimeInterval(2 * hour))
        // The last one to leave comes first, with everything that was known about it.
        let away = known.away(from: now, at: day.addingTimeInterval(2 * hour))
        #expect(away.map(\.mac) == ["ce:11:22:33:44:55", "28:24:ff:00:00:09"] && away.map(\.lastSeen) == [day.addingTimeInterval(hour), day])
        #expect(away[1].title == "Kitchen speaker" && away[1].name == "kitchen" && away[1].vendor == "Speaker Co." && away[1].model == "One" && away[1].ip == "10.0.0.56" && away[1].isBarred)
        #expect(away[0].kind == .hidden && away.allSatisfy { $0.latency == nil && !$0.isNew })
        // This Mac and the router are never away, not even under a new address of their own.
        let moved = known.meet([router, Device(mac: "ae:22:90:00:00:01", ip: "10.0.0.21", kind: .thisMac)], at: day.addingTimeInterval(3 * hour))
        #expect(known.away(from: moved, at: day.addingTimeInterval(3 * hour)).map(\.ip) == ["10.0.0.9", "10.0.0.56"])
        // Elsewhere nobody is missed, and on a network without a known router nobody can say.
        #expect(known.away(from: [Device(mac: "44:df:65:0a:0b:0c", ip: "192.168.1.1", kind: .router)], at: day).isEmpty && known.away(from: [own], at: day).isEmpty)
        // After a month it is no longer missed; after half a year only what the user said about it is left.
        #expect(known.away(from: now, at: day.addingTimeInterval(31 * 86_400)).isEmpty)
        _ = known.meet([router, own], at: day.addingTimeInterval(200 * 86_400))
        #expect(known.remembered?["ce:11:22:33:44:55"] == nil && known.firstSeen["ce:11:22:33:44:55"] == nil && known.remembered?["28:24:ff:00:00:09"] != nil)
        // It survives being written down, and can be let go of altogether.
        var again = try JSONDecoder().decode(Acquaintances.self, from: JSONEncoder().encode(known))
        #expect(again == known)
        again.forget("28:24:ff:00:00:09")
        #expect(again.labels == nil && again.barred == nil && again.firstSeen["28:24:ff:00:00:09"] == nil && again.remembered?["28:24:ff:00:00:09"] == nil)
    }

    @Test func aDeviceKeepsTheNameItWasGivenAndStaysShutOut() throws {
        var known = Acquaintances()
        let router = Device(mac: "44:df:65:01:02:03", ip: "10.0.0.1", name: "gateway", kind: .router), tv = Device(mac: "28:24:ff:00:00:09", ip: "10.0.0.56", vendor: "Sony")
        let day = Date(timeIntervalSince1970: 1_797_768_612)
        #expect(known.meet([router, tv], at: day).map(\.title) == ["gateway", "Sony device"])
        known.name("28:24:ff:00:00:09", "  Living room TV  ")
        known.bar("28:24:ff:00:00:09", true)
        known.bar("44:df:65:01:02:03", true)
        let met = known.meet([router, tv], at: day.addingTimeInterval(60))
        #expect(met[1].title == "Living room TV" && met[1].label == "Living room TV" && met[1].isBarred && met[1].firstSeen == day)
        #expect(!met[0].isBarred, "the way to everything else is never shut out, whatever the file says")
        // It all survives being written down and read again, also under another address.
        let again = try JSONDecoder().decode(Acquaintances.self, from: JSONEncoder().encode(known))
        var copy = again
        #expect(copy.meet([Device(mac: tv.mac, ip: "10.0.0.99")], at: day)[0].title == "Living room TV")
        // An empty name takes the name away; letting a device in takes it off the list.
        known.name("28:24:ff:00:00:09", " ")
        known.bar("28:24:ff:00:00:09", false)
        known.bar("44:df:65:01:02:03", false)
        #expect(known.labels == nil && known.barred == nil)
        // A file from before there were names is read as it is.
        let old = try JSONDecoder().decode(Acquaintances.self, from: Data(#"{"firstSeen":{"28:24:ff:00:00:09":788918400}}"#.utf8))
        #expect(old.firstSeen.count == 1 && old.labels == nil && old.barred == nil && old.remembered == nil)
        // A name is cut at a length that still fits a row.
        known.name("28:24:ff:00:00:09", String(repeating: "x", count: 90))
        #expect(known.labels?["28:24:ff:00:00:09"]?.count == 40)
    }
}

struct MemoryTests {
    private let day = Date(timeIntervalSince1970: 1_797_768_612)

    @Test func aLookThatLearnsLessDoesNotMakeTheListForget() throws {
        var known = Acquaintances()
        let mac = "ce:11:22:33:44:55"
        // The first look hears the name, the model and what it is.
        let heard = known.meet([Device(mac: mac, ip: "10.0.0.9", name: "Annas MacBook Air", kind: .laptop, model: "Mac14,2", offers: ["AirPlay"])], at: day)[0]
        #expect(heard.title == "Annas MacBook Air" && known.remembered?[mac] == .init(name: "Annas MacBook Air", model: "Mac14,2", kind: .laptop, ip: "10.0.0.9", lastSeen: day))
        // The next one hears nothing: a private address without a name. It is still the laptop it was.
        let silent = known.meet([Device(mac: mac, ip: "10.0.0.9", kind: .hidden)], at: day.addingTimeInterval(60))[0]
        #expect(silent.name == "Annas MacBook Air" && silent.model == "Mac14,2" && silent.kind == .laptop && silent.offers.isEmpty)
        // What it offers is of the moment and is not remembered; what is learned anew replaces the old.
        let renamed = known.meet([Device(mac: mac, ip: "10.0.0.9", name: "Studio", kind: .computer)], at: day.addingTimeInterval(120))[0]
        #expect(renamed.name == "Studio" && renamed.kind == .computer && renamed.model == "Mac14,2")
        #expect(known.remembered?[mac] == .init(name: "Studio", model: "Mac14,2", kind: .computer, ip: "10.0.0.9", lastSeen: day.addingTimeInterval(120)))
        // It survives being written down and read again.
        var again = try JSONDecoder().decode(Acquaintances.self, from: JSONEncoder().encode(known))
        #expect(again == known && again.meet([Device(mac: mac, ip: "10.0.0.77")], at: day)[0].title == "Studio")
    }

    @Test func whatADeviceIsByItsPlaceIsNotRemembered() {
        var known = Acquaintances()
        let router = Device(mac: "44:df:65:01:02:03", ip: "10.0.0.1", kind: .router), own = Device(mac: "ae:22:90:aa:bb:cc", ip: "10.0.0.20", name: "Adas-MacBook", kind: .thisMac)
        _ = known.meet([router, own, Device(mac: "28:24:ff:00:00:09", ip: "10.0.0.56")], at: day)
        // About a device that said nothing, when and where it was here; the name of this Mac is one, its place is not.
        #expect(known.remembered == ["ae:22:90:aa:bb:cc": .init(name: "Adas-MacBook"), "28:24:ff:00:00:09": .init(ip: "10.0.0.56", lastSeen: day, network: "44:df:65:01:02:03")])
        // The old router, put to other use, is whatever it then says it is.
        let demoted = known.meet([Device(mac: router.mac, ip: "10.0.0.7", kind: .unknown)], at: day)[0]
        #expect(demoted.kind == .unknown)
        // And a guess that says nothing does not overwrite one that did.
        _ = known.meet([Device(mac: "28:24:ff:00:00:09", ip: "10.0.0.56", kind: .speaker)], at: day)
        #expect(known.meet([Device(mac: "28:24:ff:00:00:09", ip: "10.0.0.56", kind: .unknown)], at: day)[0].kind == .speaker)
    }
}

struct EchoTests {
    @Test func theQuestionIsWellFormedAndAnAnswerIsToldFromEverythingElse() {
        let question = Echo.question(identifier: 0x1234, sequence: 7)
        #expect(question.prefix(2) == [8, 0] && question[4...7] == [0x12, 0x34, 0, 7] && question.count == 20)
        // A packet whose checksum is right sums up to nothing.
        #expect(Echo.checksum(question) == 0 && Echo.checksum([8, 0, 0, 0, 0x12, 0x34, 0, 7]) == 0xE5C4)
        #expect(Echo.checksum([0xFF]) == 0x00FF, "an odd byte at the end counts as the upper half of a word")
        // With the header of the network layer in front, as macOS hands it over, and without.
        let header = [UInt8](repeating: 0, count: 20).enumerated().map { $0.offset == 0 ? UInt8(0x45) : $0.element }
        #expect(Echo.isAnswer((header + [0, 0, 0, 0, 0x12, 0x34, 0, 7])[...]) && Echo.isAnswer([0, 0, 0, 0, 0x12, 0x34, 0, 7][...]))
        // A question, an error, or something cut short is no answer.
        #expect(!Echo.isAnswer((header + [8, 0, 0, 0, 0x12, 0x34, 0, 7])[...]) && !Echo.isAnswer((header + [3, 1, 0, 0, 0, 0, 0, 0])[...]))
        #expect(!Echo.isAnswer((header + [0, 0, 0])[...]) && !Echo.isAnswer([][...]))
    }

    @Test func thisMacAnswersItselfAndNonsenseIsNotAsked() {
        let times = Echo.times(to: ["127.0.0.1"], rounds: 2, waiting: 0.5)
        #expect((times["127.0.0.1"] ?? 9) < 0.25, "\(times)")
        // Nothing to ask means nothing to wait for.
        let start = Date()
        #expect(Echo.times(to: []).isEmpty && Echo.times(to: ["not an address", "999.1.1.1", "; rm -rf /"]).isEmpty)
        #expect(Date().timeIntervalSince(start) < 0.3)
    }
}

struct ServiceTests {
    @Test func aCloserLookFindsTheDoorsThatAreOpen() throws {
        // A door of our own on this Mac, on a number the system picks, and one that is shut.
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(listener) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) == 0 && listen(listener, 4) == 0 && getsockname(listener, $0, &length) == 0 }
        }
        try #require(bound)
        let open = Service(port: UInt16(bigEndian: address.sin_port), title: "Ours", scheme: "http"), shut = Service(port: 1, title: "Shut", scheme: nil)
        #expect(Services.offered(by: "127.0.0.1", among: [shut, open], waiting: 0.5) == [open])
        // An address that is none is not asked at all.
        #expect(Services.offered(by: "not an address").isEmpty)
    }

    @Test func aServiceSaysHowItIsOpened() throws {
        let web = try #require(Service.known.first { $0.port == 80 }), second = try #require(Service.known.first { $0.port == 8080 })
        #expect(web.address(on: "10.0.0.7")?.absoluteString == "http://10.0.0.7" && second.address(on: "10.0.0.7")?.absoluteString == "http://10.0.0.7:8080")
        #expect(Service.known.first { $0.port == 445 }?.address(on: "10.0.0.7")?.absoluteString == "smb://10.0.0.7")
        #expect(Service.known.first { $0.port == 631 }?.address(on: "10.0.0.7") == nil, "printing is nothing to open")
        // No door is on the list twice.
        #expect(Set(Service.known.map(\.port)).count == Service.known.count)
    }
}

@Suite(.serialized)
struct FenceTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fence(_ machine: FakeFilter) -> Fence {
        Fence(filter: PacketFilter(.radar, run: machine.run, base: { FakeFilter.base }, directory: directory))
    }

    @Test func onlySingleAddressesOfDevicesEverReachTheFilter() {
        #expect(Barred(address: "10.0.0.56", interface: "en0").checked?.address == "10.0.0.56")
        // Written anew from the number: what goes on is this Mac's own spelling.
        #expect(Barred(address: "FE80::1C2D:3EFF:FE4F:5A6B%en0", interface: "en0").checked.map { "\($0.address) \($0.family)" } == "fe80::1c2d:3eff:fe4f:5a6b inet6")
        #expect(Barred(address: "010.0.0.56", interface: "en0").checked?.address == "10.0.0.56")
        for nonsense in ["10.0.0.0/8", "10.0.0.56; pass all", "any", "", "224.0.0.251", "127.0.0.1", "0.0.0.0", "ff02::fb", "::", "::1 }", "fe80::1%en1", "10.0.0.56\npass all"] {
            #expect(Barred(address: nonsense, interface: "en0").checked == nil, "\(nonsense)")
        }
        for nonsense in ["", "en0; pass all", "0en", "en", "EN0", "en0 ", "averyveryverylonginterface0", "en0\n"] {
            #expect(Barred(address: "10.0.0.56", interface: nonsense).checked == nil, "\(nonsense)")
        }
        // One entry that is not what it has to be, and there are no rules at all.
        #expect(Fence.rules(for: [Barred(address: "10.0.0.56", interface: "en0"), Barred(address: "10.0.0.57; pass all", interface: "en0")]) == nil)
        #expect(Fence.rules(for: []) == nil && Fence.rules(for: (1...65).map { Barred(address: "10.0.1.\($0)", interface: "en0") }) == nil)
        // What this Mac starts gets out and its answers come back; everything else from the device is dropped.
        #expect(Fence.rules(for: [Barred(address: "10.0.0.56", interface: "en0"), Barred(address: "fe80::1", interface: "en0")]) == """
        pass out quick on en0 inet from any to 10.0.0.56 keep state
        block drop in quick on en0 inet from 10.0.0.56 to any
        pass out quick on en0 inet6 from any to fe80::1 keep state
        block drop in quick on en0 inet6 from fe80::1 to any

        """)
    }

    @Test func theFenceStandsForAsLongAsTheAppThatAskedForItIsThere() {
        let machine = FakeFilter(), queue = DispatchQueue(label: "fence.test")
        let keeper = FenceKeeper(fence: fence(machine), queue: queue, directory: directory) {
            ([Neighbor(ip: "10.0.0.56", mac: "28:24:ff:00:00:09", interface: "en0")], [Neighbor(ip: "fe80::1", mac: "28:24:ff:00:00:09", interface: "en0")])
        } quiet: {
            ["10.0.0.56"]
        }
        let app = Peer()
        // The table is handed over as it is, both kinds of address.
        let table = keeper.answer(.neighbors, from: app)
        #expect(table?.neighbors.map(\.ip) == ["10.0.0.56"] && table?.others.map(\.ip) == ["fe80::1"] && table?.quiet == [] && table?.isFenced == false)
        // For a look, who has fallen silent goes along; the other kind of address does not.
        let look = keeper.answer(.look, from: app)
        #expect(look?.neighbors.map(\.ip) == ["10.0.0.56"] && look?.others == [] && look?.quiet == ["10.0.0.56"])

        let tv = [Barred(address: "10.0.0.56", interface: "en0"), Barred(address: "fe80::1", interface: "en0")]
        #expect(keeper.answer(.fence(tv), from: app) == RadarReply(isFenced: true, filterRuns: true) && machine.isEnabled && machine.rules(in: .radar).contains("from 10.0.0.56 to any"))
        #expect(Lease.active == 1 && keeper.answer(.neighbors, from: app)?.isFenced == true)
        // Another set replaces the first; nothing of the old one stays.
        #expect(keeper.answer(.fence([Barred(address: "10.0.0.9", interface: "en0")]), from: app)?.isFenced == true)
        #expect(!machine.rules(in: .radar).contains("10.0.0.56") && machine.rules(in: .radar).contains("10.0.0.9") && Lease.active == 1)
        // What is not an address is refused, and the fence does not stay half up.
        #expect(keeper.answer(.fence([Barred(address: "10.0.0.9; pass all", interface: "en0")]), from: app) == RadarReply(isFenced: false, didWork: false, filterRuns: false))
        #expect(machine.rules(in: .radar).isEmpty && !machine.isEnabled && Lease.active == 0)
        #expect(keeper.answer(.fence((1...65).map { Barred(address: "10.0.1.\($0)", interface: "en0") }), from: app) == nil)

        // The app quits or crashes: the fence comes down with the connection.
        #expect(keeper.answer(.fence(tv), from: app)?.isFenced == true && machine.isEnabled)
        app.end()
        #expect(machine.rules(in: .radar).isEmpty && !machine.isEnabled && machine.loaded == FakeFilter.base && Lease.active == 0)
        // No address lifts it, and lifting what is not there is harmless.
        let next = Peer()
        #expect(keeper.answer(.fence(tv), from: next)?.isFenced == true)
        #expect(keeper.answer(.fence([]), from: next) == RadarReply(isFenced: false, filterRuns: false) && !machine.isEnabled)
        #expect(keeper.answer(.fence([]), from: next) == RadarReply(isFenced: false, filterRuns: false))
        // A helper that died while the fence stood finds it at its next start and takes it down.
        #expect(keeper.answer(.fence(tv), from: next)?.isFenced == true)
        let reborn = FenceKeeper(fence: fence(machine), queue: queue, directory: directory) { ([], []) }
        reborn.recover()
        #expect(machine.rules(in: .radar).isEmpty && !machine.isEnabled)
        next.end()
        // Nothing else can be asked for under this name.
        #expect((try? JSONDecoder().decode(RadarCall.self, from: Data(#"{"shell":{"_0":"pfctl -d"}}"#.utf8))) == nil)
    }
}

struct BonjourTests {
    private func heard(_ type: String, _ instance: String, _ facts: [String: String] = [:], at address: String = "10.0.0.7") -> Heard {
        Heard(address: address, type: type, instance: instance, facts: facts)
    }

    private func kind(_ offer: Offer?) -> DeviceKind {
        DeviceKind.guess(from: offer?.clues ?? [], announced: offer?.kind, isGateway: false, isOwn: false, hasPrivateAddress: true)
    }

    @Test func whatIsHeardBecomesOneOfferPerAddress() throws {
        let offers = Bonjour.gather([
            heard("_airplay._tcp", "Living Room", ["model": "AppleTV6,2", "features": "0x5A7FFFF7,0x1E"]), heard("_mediaremotetv._tcp", "Living Room"),
            heard("_raop._tcp", "AABBCCDDEEFF@Living Room", ["am": "AppleTV6,2"]),
            // A speaker: AirPlay without pictures.
            heard("_airplay._tcp", "Kitchen", ["features": "0x4A7FCA00,0xBC354BD0"], at: "10.0.0.8"), heard("_raop._tcp", "112233445566@Kitchen", at: "10.0.0.8"),
            // A cast device says its name along with the offer, not as the offer's name.
            heard("_googlecast._tcp", "Chromecast-Ultra-0123456789abcdef", ["fn": "Den TV", "md": "Chromecast Ultra"], at: "10.0.0.9"),
        ])
        #expect(offers.count == 3)
        #expect(offers["10.0.0.7"] == Offer(name: "Living Room", model: "AppleTV6,2", says: ["AirPlay"], kind: .tv))
        #expect(offers["10.0.0.8"] == Offer(name: "Kitchen", model: nil, says: ["AirPlay"], kind: .speaker))
        #expect(offers["10.0.0.9"] == Offer(name: "Den TV", model: "Chromecast Ultra", says: ["Google Cast"], kind: .tv))
        #expect(kind(offers["10.0.0.7"]) == .tv && kind(offers["10.0.0.8"]) == .speaker && kind(offers["10.0.0.9"]) == .tv)
        #expect(Bonjour.gather([]).isEmpty)
    }

    @Test func aMacThatSharesAPrinterIsAMacAndGoesByItsOwnName() throws {
        let mac = try #require(Bonjour.gather([
            heard("_ipp._tcp", "Laser @ Annas MacBook Pro", ["ty": "Contoso Laser 400"]), heard("_smb._tcp", "Annas MacBook Pro"), heard("_rfb._tcp", "Annas MacBook Pro"),
            heard("_ssh._tcp", "Annas MacBook Pro"), heard("_airplay._tcp", "Annas MacBook Pro", ["model": "Mac15,6", "features": "0x4A7FDFD5,0xBC155FDE"]),
            heard("_companion-link._tcp", "Annas MacBook Pro"),
        ])["10.0.0.7"])
        // What it offers is listed in one order whatever came in first, and nothing twice.
        #expect(mac.name == "Annas MacBook Pro" && mac.model == "Mac15,6" && mac.says == ["AirPlay", "Screen sharing", "File sharing", "Remote login", "Printing"])
        // Taken by its services alone it would be a printer; what it says it is counts for more.
        #expect(mac.kind == .printer && kind(mac) == .laptop)
        // The models Apple gives its computers, as they are announced.
        for (model, expected) in [("iMac21,1", DeviceKind.computer), ("Mac14,2", .computer), ("Macmini9,1", .computer), ("AudioAccessory5,1", .speaker), ("AppleTV11,1", .tv),
                                  ("iPad13,1", .phone), ("RealityDevice14,1", .hidden),
                                  // And the names others give theirs, which come in several words.
                                  ("Google Home Mini", .speaker), ("Nest Audio", .speaker), ("Google Nest Hub", .home), ("Fire TV Stick 4K", .tv), ("Chromecast Ultra", .tv),
                                  ("Contoso Laser 400", .hidden)] {
            #expect(kind(Offer(model: model)) == expected, "\(model)")
        }
    }

    @Test func somebodyWhoSpeaksForOthersIsNotNamedAfterOneOfThem() throws {
        // A box that puts the speakers of the house on the network: two names of one kind at one address.
        let box = try #require(Bonjour.gather([heard("_airplay._tcp", "Bath"), heard("_airplay._tcp", "Bedroom"), heard("_raop._tcp", "AA@Bath"),
                                               heard("_raop._tcp", "BB@Bedroom"), heard("_ssh._tcp", "homeserver")])["10.0.0.7"])
        #expect(box.name == "homeserver" && box.says == ["AirPlay", "Remote login"])
        let nameless = try #require(Bonjour.gather([heard("_airplay._tcp", "Bath"), heard("_airplay._tcp", "Bedroom")])["10.0.0.7"])
        #expect(nameless.name == nil && nameless.kind == nil)
    }

    @Test func whatADeviceOffersSaysWhatItIs() throws {
        func kind(_ types: [String], _ facts: [String: String] = [:]) -> DeviceKind? {
            Bonjour.gather(types.map { heard($0, "x", facts) })["10.0.0.7"]?.kind
        }
        #expect(kind(["_ipps._tcp", "_uscan._tcp", "_smb._tcp"]) == .printer && kind(["_pdl-datastream._tcp"]) == .printer)
        #expect(kind(["_androidtvremote2._tcp", "_spotify-connect._tcp"]) == .tv && kind(["_sonos._tcp", "_airplay._tcp"]) == .speaker)
        // A screen that also plays music is a screen; AirPlay that does not say which it is decides nothing.
        #expect(kind(["_airplay._tcp", "_spotify-connect._tcp"], ["features": "0x5A7FFFF7"]) == .tv && kind(["_airplay._tcp"]) == nil)
        #expect(kind(["_raop._tcp"]) == .speaker && kind(["_spotify-connect._tcp"]) == .speaker)
        #expect(kind(["_hap._tcp"], ["ci": "17"]) == .camera && kind(["_hap._tcp"], ["ci": "31"]) == .tv && kind(["_hap._tcp"], ["ci": "26"]) == .speaker)
        #expect(kind(["_hap._tcp"], ["ci": "5"]) == .home && kind(["_hap._tcp"]) == .home && kind(["_hap._tcp"], ["ci": "nonsense"]) == .home)
        #expect(kind(["_esphomelib._tcp"]) == .home && kind(["_hue._tcp"]) == .home && kind(["_axis-video._tcp"]) == .camera && kind(["_airport._tcp"]) == .router)
        // Many things share files. Only what offers nothing else is storage.
        #expect(Bonjour.gather([heard("_nfs._tcp", "x"), heard("_afpovertcp._tcp", "x"), heard("_smb._tcp", "x")])["10.0.0.7"]?.says == ["File sharing", "File sharing (older Macs)", "NFS"])
        // What is announced goes by the words a closer look uses for the same thing.
        #expect(Set(["File sharing", "File sharing (older Macs)", "Screen sharing", "Remote login", "Printing", "AirPlay"]).isSubset(of: Set(Service.known.map(\.title))))
        #expect(kind(["_smb._tcp", "_afpovertcp._tcp"]) == .storage && kind(["_smb._tcp", "_adisk._tcp"]) == .storage && kind(["_smb._tcp", "_ssh._tcp"]) == .computer)
        #expect(kind(["_workstation._tcp"]) == .computer && kind(["_apple-mobdev2._tcp"]) == .phone && kind(["_companion-link._tcp"]) == nil)
        // KDE Connect says what the device is and what it is called; the name of its offer is a number.
        let connected = Bonjour.gather([heard("_kdeconnect._udp", "0f3c9a1e77b24d0a8f65c2d4e9b1a7c3", ["name": "Annas Pixel", "type": "phone", "protocol": "8"]),
                                        heard("_smb._tcp", "x", ["name": "not a name", "type": "tv"])])["10.0.0.7"]
        #expect(connected == Offer(name: "Annas Pixel", says: ["File sharing", "KDE Connect"], kind: .phone))
        #expect(kind(["_kdeconnect._udp"], ["type": "desktop"]) == .computer && kind(["_kdeconnect._udp"], ["type": "Laptop"]) == .laptop)
        #expect(kind(["_kdeconnect._udp"], ["type": "tablet"]) == .phone && kind(["_kdeconnect._udp"], ["type": "fridge"]) == nil && kind(["_kdeconnect._udp"]) == nil)
        // A Linux machine puts its hardware address behind its name.
        #expect(Bonjour.gather([heard("_workstation._tcp", "nuc [aa:bb:cc:dd:ee:ff]")])["10.0.0.7"]?.name == "nuc")
        #expect(Bonjour.showsPictures("0x5A7FFFF7,0x1E") == true && Bonjour.showsPictures("0x4A7FCA00,0xBC354BD0") == false)
        #expect(Bonjour.showsPictures(nil) == nil && Bonjour.showsPictures("yes") == nil && Bonjour.showsPictures("0xZZ") == nil)
    }

    @Test func textFromStrangersIsMadeSafeToShow() {
        // No line breaks, no marks that turn the reading direction around, nothing endless.
        #expect(Bonjour.plain("Evil\u{202E}txt\nname\u{0007}") == "Evil txt name" && Bonjour.plain("  Küche   links ") == "Küche links")
        #expect(Bonjour.plain("") == nil && Bonjour.plain("\u{200B}\n") == nil && Bonjour.plain(String(repeating: "a", count: 200))?.count == 63)
        #expect(Bonjour.gather([heard("_airplay._tcp", "\n")])["10.0.0.7"]?.name == nil)

        // What comes along with an offer, as it comes over the wire: a length, then "key=value".
        func record(_ entries: [String]) -> [UInt8] { entries.flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } }
        func facts(_ bytes: [UInt8]) -> [String: String] { bytes.withUnsafeBufferPointer(Bonjour.facts) }
        #expect(facts(record(["model=AppleTV6,2", "Features=0x5A7FFFF7,0x1E", "flag", "secret=1", "fn=Den\u{202E} TV", "model=Second"]))
            == ["model": "AppleTV6,2", "features": "0x5A7FFFF7,0x1E", "fn": "Den TV"])
        // A length that points past the end ends the reading; what stood before it is kept.
        #expect(facts(record(["md=Cast"]) + [200, 65, 66]) == ["md": "Cast"] && facts([]).isEmpty && facts([0, 5]).isEmpty && facts(record(["ci="])).isEmpty)
        // An empty entry is passed over, as the rules of the format ask for.
        #expect(facts([0] + record(["md=Cast"])) == ["md": "Cast"] && facts([0]).isEmpty)
    }

    @Test func listeningEndsOnTimeAndCanBeDoneAgain() {
        // Whatever the network of the machine that runs this holds: the conversation with the
        // system is opened and closed ten times over, each time for as long as was asked.
        let start = Date()
        for _ in 0..<10 { _ = Bonjour.listen(for: 0.15) }
        #expect(Date().timeIntervalSince(start) < 6)
    }

    @Test func theAppDeclaresExactlyTheServicesItListensFor() throws {
        // macOS hands an app only the kinds of service it has declared.
        let plist = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Info.plist")
        let info = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        #expect(info["NSBonjourServices"] as? [String] == Bonjour.types && Set(Bonjour.types).count == Bonjour.types.count)
        #expect(Bonjour.types.allSatisfy { $0.hasPrefix("_") && ($0.hasSuffix("._tcp") || $0.hasSuffix("._udp")) } && (info["NSLocalNetworkUsageDescription"] as? String)?.isEmpty == false)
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
        world.offers = { [:] }
        world.vendors = { macs in Dictionary(uniqueKeysWithValues: macs.filter { $0.hasPrefix("44") }.map { ($0, "Router Works") }) }
        world.ask = { _ in }
        world.isOpen = { _ in true }
        // The router answers quickly, the speaker slowly, the phone not at all.
        world.echo = { ips in ["10.0.0.1": 0.0021, "10.0.0.56": 0.048, "10.0.0.20": 9].filter { ips.contains($0.key) } }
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
        // How long each took to answer; this Mac is not asked, and a device that keeps silent has no time.
        #expect(devices.map(\.latency) == [0.0021, 0, nil, 0.048] && devices.allSatisfy { $0.interface == "en0" })
        // Everything can be shut out but this Mac and the way to everything else.
        #expect(devices.map(\.canBeBarred) == [false, false, true, true])
    }

    @Test func whatADeviceAnnouncesNamesItAndSaysWhatItIs() throws {
        var (world, _) = world(link: Link(interface: "en0", address: "10.0.0.20", prefix: 24, gateway: "10.0.0.1"))
        world.offers = {
            ["10.0.0.9": Offer(name: "Annas MacBook Air", model: "Mac14,2", says: ["AirPlay", "File sharing"], kind: .tv),
             "10.0.0.56": Offer(name: "Kitchen", says: ["AirPlay", "Sonos"], kind: .speaker),
             "10.0.0.1": Offer(name: "Somebody else", kind: .printer),
             // Announced from somewhere this look does not reach.
             "192.168.64.3": Offer(name: "Elsewhere", kind: .printer), "10.0.0.99": Offer(name: "Gone", kind: .tv)]
        }
        guard case .devices(let devices) = Radar.scan(world) else {
            Issue.record("the look came back without devices")
            return
        }
        #expect(devices.map(\.ip) == ["10.0.0.1", "10.0.0.20", "10.0.0.9", "10.0.0.56"])
        // A private address that says it is a MacBook is one: its words count for more than the
        // screen it also offers. The router stays the router, whatever is announced from it.
        #expect(devices.map(\.kind) == [.router, .thisMac, .laptop, .speaker])
        let laptop = devices[2]
        #expect(laptop.name == "Annas MacBook Air" && laptop.title == "Annas MacBook Air" && laptop.model == "Mac14,2" && laptop.offers == ["AirPlay", "File sharing"])
        // The name its owner gave it comes before the one the router knows it by.
        #expect(devices[3].name == "Kitchen" && devices[3].offers == ["AirPlay", "Sonos"] && devices[3].model == nil)
        #expect(devices[1].offers.isEmpty && devices[1].model == nil)

        // Without words, what it offers says what it is; without either it stays what it was.
        world.offers = { ["10.0.0.9": Offer(name: "Den", says: ["AirPlay"], kind: .tv)] }
        guard case .devices(let again) = Radar.scan(world) else { return }
        #expect(again.map(\.kind) == [.router, .thisMac, .tv, .speaker] && again[2].title == "Den" && again[3].name == "kitchen")
    }

    /// A look at a network where macOS shows an app nobody, as it does since macOS 27.
    private func shut(answers: [String: TimeInterval] = [:], offers: [String: Offer]? = [:], isOpen: Bool = true) -> (Radar.World, asked: () -> [String]) {
        final class Asked: @unchecked Sendable { var addresses: [String] = [] }
        let asked = Asked()
        var (world, _) = world(link: Link(interface: "en0", address: "10.0.0.20", prefix: 24, gateway: "10.0.0.1"))
        world.neighbors = { [] }
        world.announcements = { [:] }
        world.names = { _ in [:] }
        world.ask = { asked.addresses.append($0) }
        world.isOpen = { _ in isOpen }
        world.offers = { offers }
        world.echo = { ips in answers.filter { ips.contains($0.key) } }
        return (world, { asked.addresses })
    }

    private func devices(_ look: Look) -> [Device] {
        if case .devices(let devices) = look { return devices }
        Issue.record("the look came back as \(look)")
        return []
    }

    @Test func withoutANetworkOrWithoutPermissionThereIsNothingToShow() {
        let (offline, knocks) = world(link: nil)
        #expect(Radar.scan(offline) == .offline && knocks().isEmpty)
        // The user has not said yes. macOS says so for the announcements, or lets nothing out.
        // The question is put through the router's address, which is the one sure to be local,
        // and the helper is not asked, whatever it could read.
        for (offers, isOpen) in [([String: Offer]?.none, true), ([:], false)] {
            var (blocked, asked) = shut(offers: offers, isOpen: isOpen)
            blocked.helper = {
                Issue.record("the helper was asked behind the user's back")
                return nil
            }
            #expect(Radar.scan(blocked) == .blocked && asked() == ["10.0.0.1"])
        }
    }

    @Test func whatMacOSKeepsFromAppsTheHelperTells() {
        var (world, asked) = shut(answers: ["10.0.0.1": 0.002])
        world.helper = {
            Neighborhood(neighbors: [
                // The router is in the table twice, once pinned by macOS.
                Neighbor(ip: "10.0.0.1", mac: "44:df:65:01:02:03", interface: "en0"), Neighbor(ip: "10.0.0.1", mac: "44:df:65:01:02:03", interface: "en0"),
                Neighbor(ip: "10.0.0.20", mac: "ae:22:90:aa:bb:cc", interface: "en0", isOwn: true), Neighbor(ip: "10.0.0.9", mac: "ce:11:22:33:44:55", interface: "en0"),
                Neighbor(ip: "10.0.0.56", mac: "28:24:ff:00:00:09", interface: "en0"),
            ])
        }
        let all = devices(Radar.scan(world))
        #expect(all.map(\.kind) == [.router, .thisMac, .hidden, .unknown] && all.map(\.mac) == ["44:df:65:01:02:03", "ae:22:90:aa:bb:cc", "ce:11:22:33:44:55", "28:24:ff:00:00:09"])
        #expect(asked().isEmpty && all.map(\.latency) == [0.002, 0, nil, nil])

        // The kernel keeps an entry for twenty minutes. Who was just asked and has not been heard
        // from for two is gone, unless it answers after all.
        let whole = world.helper
        world.helper = { whole().map { Neighborhood(neighbors: $0.neighbors, quiet: ["10.0.0.9", "10.0.0.56", "10.0.0.1"]) } }
        #expect(devices(Radar.scan(world)).map(\.ip) == ["10.0.0.1", "10.0.0.20"])
        // Nobody else is here, and the helper would know: that is an answer as well.
        world.helper = { Neighborhood(neighbors: []) }
        world.echo = { _ in [:] }
        #expect(devices(Radar.scan(world)).map(\.kind) == [.thisMac])
    }

    @Test func withoutTheHelperWhoAnswersIsStillFound() {
        let kitchen = Offer(name: "Kitchen", says: ["AirPlay"], kind: .speaker)
        let (world, _) = shut(answers: ["10.0.0.1": 0.002, "10.0.0.30": 0.05], offers: ["10.0.0.56": kitchen, "192.168.64.3": kitchen, "10.0.0.20": Offer(name: "Adas MacBook")])
        let found = devices(Radar.scan(world))
        // By a ping, by what it announces; not from another network, and this Mac once.
        #expect(found.map(\.ip) == ["10.0.0.1", "10.0.0.20", "10.0.0.30", "10.0.0.56"] && found.map(\.kind) == [.router, .thisMac, .unknown, .speaker])
        #expect(found.allSatisfy { $0.mac == nil && !$0.canBeBarred } && Set(found.map(\.id)).count == 4 && found[1].name == "Adas MacBook" && found[3].title == "Kitchen")
        // Not a soul: then only root can tell whether somebody keeps silent.
        #expect(Radar.scan(shut().0) == .unread)
    }
}

struct SpeedTests {
    @Test func theToolsReportIsReadAndOnlyAWholeMeasurementCounts() throws {
        let report = #"{"base_rtt":55.9,"dl_bytes_transferred":246177450,"dl_throughput":281709376,"interface_name":"en0","responsiveness":209.6,"ul_bytes_transferred":87687166,"ul_throughput":74892808,"test_endpoint":"edge.example"}"#
        let day = Date(timeIntervalSince1970: 1_797_768_612)
        let result = try #require(SpeedTest.parse(Data(report.utf8), at: day))
        #expect(result.down == 281_709_376 && result.up == 74_892_808 && result.latency == 55.9 && result.responsiveness == 209.6 && result.interface == "en0")
        #expect(abs(result.megabytes - 333.86) < 0.1 && abs((result.loadedLatency ?? 0) - 286.3) < 0.1 && result.date == day)
        // Half a report, nonsense, or numbers that are none: no measurement.
        #expect(SpeedTest.parse(Data(#"{"dl_throughput":100}"#.utf8), at: day) == nil && SpeedTest.parse(Data("not json".utf8), at: day) == nil)
        #expect(SpeedTest.parse(Data(#"{"dl_throughput":-1,"ul_throughput":5}"#.utf8), at: day) == nil)
        // What was not measured is left out instead of made up.
        let bare = try #require(SpeedTest.parse(Data(#"{"dl_throughput":1000000,"ul_throughput":500000,"base_rtt":0}"#.utf8), at: day))
        #expect(bare.latency == nil && bare.responsiveness == nil && bare.loadedLatency == nil && bare.megabytes == 0)
    }

    /// What the tool of macOS 27 reported for a real line, measured one way after the other,
    /// with its long lists cut to their first ten entries.
    private let real = #"{"base_rtt":45.216,"dl_bytes_transferred":121810691,"dl_flows":6,"dl_phase_duration":5.913,"dl_responsiveness":390.111,"dl_throughput":190669280,"il_h2_req_resp":[33.77,32.54,29.59,39.33,36.49,35.28,32.88,38.31],"il_tcp_handshake_443":[38,37,36,37,37,38,37,38],"il_tls_handshake":[49,63,67,57,59,71,75,68],"interface_name":"en0","lud_foreign_dl_h2_req_resp":[127,100,107,90,95,98,89,82,69,66],"lud_foreign_dl_tcp_handshake_443":[69,114,207,167,122,207,110,130,139,98],"lud_foreign_dl_tls_handshake":[239,188,87,156,152,149,127,137,108,111],"lud_foreign_ul_h2_req_resp":[52,32,35,32,87,84,111,39,48,34],"lud_foreign_ul_tcp_handshake_443":[215,177,42,87,132,49,59,36,80,84],"lud_foreign_ul_tls_handshake":[51,107,69,113,117,118,38,92,54,55],"lud_self_dl_h2_req_resp":[74,135,241,198,163,123,112,130,141,135],"lud_self_ul_h2_req_resp":[216,216,216,216,197,148,102,34,39,302],"test_endpoint":"defra3-edge-bx-025.aaplimg.com","ul_bytes_transferred":39452670,"ul_flows":6,"ul_phase_duration":5.895,"ul_responsiveness":545.568,"ul_throughput":68217600}"#

    @Test func everythingTheToolSaysAboutARealLineIsRead() throws {
        let day = Date(timeIntervalSince1970: 1_797_768_612)
        let result = try #require(SpeedTest.parse(Data(real.utf8), at: day))
        #expect(result.down == 190_669_280 && result.up == 68_217_600 && result.interface == "en0" && abs(result.megabytes - 161.26) < 0.01)
        // Measured one way after the other, the tool says how the line answers in each: the slower one counts.
        #expect(abs((result.responsiveness ?? 0) - 390.111) < 0.001)
        // Round trips while idle, while loading and while sending, each with its middle and its spread.
        let idle = try #require(result.idle), loading = try #require(result.underDownload), sending = try #require(result.underUpload)
        #expect(idle.count == 8 && abs(idle.median - 35.28) < 0.01 && idle.worst == 39.33 && abs(idle.jitter - 3.686) < 0.01)
        #expect(loading.count == 10 && loading.median == 95 && loading.worst == 127 && sending.count == 10)
        #expect(result.idleLatency == idle.median && result.loadedLatency == max(loading.median, sending.median))
        // Where the server stands is in its name.
        #expect(result.endpoint == "defra3-edge-bx-025.aaplimg.com" && result.place == "Frankfurt")
        // It survives being written down and read again, and a file from before all this still reads.
        let coder = JSONEncoder()
        coder.dateEncodingStrategy = .iso8601
        let reader = JSONDecoder()
        reader.dateDecodingStrategy = .iso8601
        #expect(try reader.decode(SpeedResult.self, from: coder.encode(result)) == result)
        let old = try reader.decode(SpeedResult.self, from: Data(#"{"date":"2026-12-20T19:14:04Z","down":73818728,"interface":"en0","latency":54.9,"megabytes":164.2,"up":69324480}"#.utf8))
        #expect(old.down == 73_818_728 && old.idle == nil && old.trace == nil && old.idleLatency == 54.9 && old.loadedLatency == nil && old.place == nil)
    }

    @Test func aSpreadSaysTheMiddleTheWobbleAndTheSlowEnd() throws {
        let spread = try #require(Spread([10, 30, 20, 40, 1000]))
        #expect(spread.median == 30 && spread.worst == 1000 && spread.count == 5 && spread.jitter == (20 + 10 + 20 + 960) / 4)
        #expect(try #require(Spread([12])) == Spread(median: 12, jitter: 0, worst: 12, count: 1))
        // What is no round trip is left out, and nothing is no spread.
        #expect(Spread([]) == nil && Spread([-1, 0, .nan, .infinity]) == nil && Spread([5, -1, .nan])?.count == 1)
        // Nineteen out of twenty are quicker than the slow end.
        #expect(Spread((1...100).map(Double.init))?.worst == 96)
    }

    @Test func aServersNameSaysWhereItStands() {
        #expect(SpeedTest.place(of: "chzrh2-edge-bx-011.aaplimg.com") == "Zurich" && SpeedTest.place(of: "uslax1-edge-lx-003.aaplimg.com") == "Los Angeles")
        // A city that is not on the list is named by its letters; a name of another make says nothing.
        #expect(SpeedTest.place(of: "ptopo1-edge-bx-001.aaplimg.com") == "OPO")
        #expect(SpeedTest.place(of: "edge.example") == nil && SpeedTest.place(of: "") == nil && SpeedTest.place(of: "defrankfurt-1.example") == nil)
        // A name that is none is not kept at all.
        let odd = SpeedTest.parse(Data(#"{"dl_throughput":1,"ul_throughput":1,"test_endpoint":"a b<script>"}"#.utf8), at: Date())
        #expect(odd != nil && odd?.endpoint == nil)
    }

    @Test func aMeasurementSaysWhereTheLimitIs() {
        func result(down: Double, _ change: (inout SpeedResult) -> Void) -> [Finding] {
            var result = SpeedResult(date: Date(), down: down * 1_000_000, up: 60_000_000, idle: Spread(median: 20, jitter: 2, worst: 26, count: 8))
            change(&result)
            return Diagnosis.findings(for: result)
        }
        let strong = LinkFacts(isWireless: true, rate: 1_200_000_000, signal: -48, noise: -92, channel: 36, band: "5 GHz", width: 80, standard: "Wi-Fi 6")
        // A fast Wi-Fi link and a slower line: the line is the limit.
        let line = result(down: 190) { $0.link = strong }
        #expect(line.first == Finding(title: "The line is the limit, not the Wi-Fi", detail: "Wi-Fi link: 1200 Mbit/s, very strong signal, -48 dBm.", grade: .good))
        // The line delivers about all the Wi-Fi link lets through: the Wi-Fi is the limit.
        let wifi = result(down: 82) { $0.link = LinkFacts(isWireless: true, rate: 144_000_000, signal: -66, band: "2.4 GHz", standard: "Wi-Fi 4") }
        #expect(wifi.first?.title == "The Wi-Fi is the limit" && wifi.first?.detail == "The link runs at 144 Mbit/s, of which about 86 get through. Wi-Fi 4 · 2.4 GHz." && wifi.first?.grade == .fair)
        #expect(result(down: 30) { $0.link = LinkFacts(isWireless: true, rate: 86_000_000, signal: -81) }.first?.title == "The Wi-Fi signal is weak")
        // A cable that runs at a hundred, and a line that could do more.
        #expect(result(down: 94) { $0.link = LinkFacts(isWireless: false, rate: 100_000_000) }.first?.title == "The cable link is the limit")
        #expect(result(down: 94) { $0.link = LinkFacts(isWireless: false, rate: 1_000_000_000) }.first?.title == "The line is the limit, not the cable")
        // Nothing known about the link: nothing is claimed about it.
        #expect(result(down: 94) { _ in }.isEmpty)

        // How the line answers while it is busy, as a grade, and which way slows it.
        #expect(["A+", "A", "B", "C", "D", "F"] == [2, 20, 45, 120, 300, 900].map(Diagnosis.grade(forDelay:)))
        let quick = result(down: 94) { $0.underDownload = Spread(median: 31, jitter: 3, worst: 40, count: 60); $0.underUpload = Spread(median: 28, jitter: 3, worst: 44, count: 60) }
        #expect(quick == [Finding(title: "Stays quick while busy · A", detail: "20 ms idle, 31 ms while busy. A call does not notice a download.", grade: .good)])
        let slow = result(down: 94) { $0.underDownload = Spread(median: 46, jitter: 3, worst: 60, count: 60); $0.underUpload = Spread(median: 118, jitter: 9, worst: 240, count: 60) }
        #expect(slow == [Finding(title: "Slows down while busy · C", detail: "20 ms idle, 118 ms while busy. Sending is what slows it.", grade: .fair)])
        #expect(result(down: 94) { $0.underDownload = Spread(median: 640, jitter: 90, worst: 900, count: 60) }.first?.title == "Stalls while busy · F")
        // Without the lists, the tool's own figure for the busy line is used.
        #expect(result(down: 94) { $0.responsiveness = 300 }.first?.title == "Slows down while busy · C")

        // The user's own part of the way: the router.
        let near = result(down: 94) { $0.router = RouterProbe(idle: Spread([1.8, 2.0, 1.9]), loaded: Spread([2.4, 2.8, 2.6]), asked: 20, lost: 0) }
        #expect(near == [Finding(title: "The router answers at once", detail: "1.9 ms idle, 2.6 ms while busy, none lost.", grade: .good)])
        #expect(result(down: 94) { $0.router = RouterProbe(idle: Spread([24, 30, 28]), asked: 20, lost: 1) }.first?.title == "The way to the router is slow")
        #expect(result(down: 94) { $0.router = RouterProbe(idle: Spread([2]), asked: 20, lost: 4) }.first?.title == "The way to the router loses packets")
        #expect(result(down: 94) { $0.router = RouterProbe() }.isEmpty)
    }

    @Test func aRunIsJudgedByHowEvenlyItDeliveredWhileLoading() {
        let ramp = [20.0, 120, 240], idle = [Double](repeating: 0.9, count: 20)
        // The way down is only judged while it was loading: getting up to speed and the time
        // the line was sending say nothing about how it holds its speed.
        #expect((SpeedTrace(down: ramp + [Double](repeating: 300, count: 20) + idle).unevenness ?? 1) < 0.01)
        let waves = SpeedTrace(down: ramp + (0..<20).map { 300 + ($0 % 2 == 0 ? 60.0 : -60) } + idle)
        #expect(abs((waves.unevenness ?? 0) - 0.2) < 0.02)
        #expect(SpeedTrace(down: [100, 200, 300]).unevenness == nil && SpeedTrace().unevenness == nil && SpeedTrace(down: idle.map { _ in 0 }).unevenness == nil)
        let even = Diagnosis.findings(for: { var result = SpeedResult(date: Date(), down: 1, up: 1); result.trace = SpeedTrace(down: ramp + [Double](repeating: 300, count: 20)); return result }())
        #expect(even == [Finding(title: "Delivers evenly", detail: "The speed held steady for the whole measurement.", grade: .good)])
    }

    @Test func aResultIsSaidInWhatItIsGoodFor() {
        func verdicts(down: Double, up: Double, latency: Double? = 20, rpm: Double? = 900) -> [String: (String, SpeedVerdict.Grade)] {
            let result = SpeedResult(date: Date(), down: down * 1_000_000, up: up * 1_000_000, latency: latency, responsiveness: rpm)
            return Dictionary(uniqueKeysWithValues: SpeedVerdict.verdicts(for: result).map { ($0.title, ($0.detail, $0.grade)) })
        }
        let fast = verdicts(down: 280, up: 75)
        #expect(fast["4K streaming"]?.0 == "11 streams at once" && fast["Video calls"]?.1 == .good && fast["Games and remote desktops"]?.1 == .good)
        #expect(fast["Sending 1 GB"]?.0 == "About 2 min" && fast["Loading 10 GB"]?.0 == "About 5 min")
        // Fast, but slow to answer once it is busy: calls suffer, and that is said.
        let laggy = verdicts(down: 280, up: 75, latency: 56, rpm: 210)
        #expect(laggy["Video calls"]?.0 == "Fine alone, choppy while something loads" && laggy["Games and remote desktops"]?.1 == .fair)
        let slow = verdicts(down: 6, up: 0.8, latency: 140, rpm: 90)
        #expect(slow["4K streaming"]?.0 == "Will buffer" && slow["Video calls"]?.0 == "Too little upload" && slow["Games and remote desktops"]?.1 == .poor)
        #expect(slow["Sending 1 GB"]?.0 == "About 2 h 47 min" && slow["Loading 10 GB"]?.1 == .poor)
        // No latency measured: nothing is claimed about what depends on it.
        #expect(verdicts(down: 50, up: 10, latency: nil, rpm: nil)["Games and remote desktops"] == nil)
        // And all of it in one sentence.
        func summary(down: Double, up: Double, latency: Double = 20) -> String {
            SpeedVerdict.summary(of: SpeedVerdict.verdicts(for: SpeedResult(date: Date(), down: down * 1_000_000, up: up * 1_000_000, latency: latency, responsiveness: 900)))
        }
        #expect(summary(down: 280, up: 75) == "A fast line." && summary(down: 280, up: 75, latency: 56) == "A good line.")
        #expect(summary(down: 280, up: 3) == "A line with weak spots." && summary(down: 6, up: 0.8, latency: 140) == "A slow line.")
        #expect(SpeedVerdict.duration(40) == "40 s" && SpeedVerdict.duration(0.2) == "1 s" && SpeedVerdict.duration(.infinity) == "forever")
    }

    @Test func earlierMeasurementsSayWhatIsUsual() {
        var history = SpeedHistory()
        let day = Date(timeIntervalSince1970: 1_797_000_000)
        for (index, down) in [300.0, 100, 320].enumerated() { history.add(SpeedResult(date: day.addingTimeInterval(Double(index) * 3600), down: down, up: 1)) }
        let today = SpeedResult(date: day.addingTimeInterval(86_400), down: 250, up: 1)
        // The middle one, so that one bad day does not move it.
        #expect(history.usual(before: today) == 300)
        #expect(history.usual(before: history.results[1]) == nil, "one earlier measurement says nothing yet")
        #expect(history.best == 320)
        for index in 0..<80 {
            var result = SpeedResult(date: day.addingTimeInterval(Double(index) * 60), down: 1, up: 1)
            result.trace = SpeedTrace(down: [1, 2, 3], up: [1])
            history.add(result)
        }
        #expect(history.results.count == 60)
        // How a run went second by second is kept for the latest few only.
        #expect(history.results.filter { $0.trace != nil }.count == 8 && history.results.last?.trace != nil && history.results.first?.trace == nil)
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
