import ForcequitterKit
import Foundation

/// What kind of thing a device most likely is. A guess from what the device says about itself,
/// never from what it does.
public enum DeviceKind: String, Codable, Sendable {
    case router, networkSwitch, thisMac, laptop, computer, server, phone, watch, tv, speaker, console, printer, camera, storage, home
    /// Shows a made-up hardware address, as phones, tablets and watches do.
    case hidden
    case unknown

    public var title: String {
        switch self {
        case .router: "Router or access point"
        case .networkSwitch: "Network switch"
        case .thisMac: "This Mac"
        case .laptop: "Laptop"
        case .computer: "Computer"
        case .server: "Server"
        case .phone: "Phone or tablet"
        case .watch: "Watch"
        case .tv: "TV or streaming box"
        case .speaker: "Speaker"
        case .console: "Game console"
        case .printer: "Printer"
        case .camera: "Camera"
        case .storage: "Network storage"
        case .home: "Smart home device"
        case .hidden: "Private address, likely a phone"
        case .unknown: "Unknown device"
        }
    }

    public var symbol: String {
        switch self {
        case .router: "wifi.router"
        case .networkSwitch: "point.3.filled.connected.trianglepath.dotted"
        case .thisMac, .laptop: "laptopcomputer"
        case .computer: "desktopcomputer"
        case .server: "server.rack"
        case .phone, .hidden: "iphone"
        case .watch: "applewatch"
        case .tv: "tv"
        case .speaker: "hifispeaker"
        case .console: "gamecontroller"
        case .printer: "printer"
        case .camera: "web.camera"
        case .storage: "externaldrive.connected.to.line.below"
        case .home: "lightbulb"
        case .unknown: "questionmark.circle"
        }
    }

    /// Words that give a device away, in its name, its maker's name or what it announces. The
    /// order settles what a name with two such words is: a "nintendo-switch" is a console.
    private static let hints: [(kind: DeviceKind, words: [String])] = [
        (.speaker, ["sonos", "homepod", "speaker", "soundbar", "bose", "denon", "heos"]),
        (.tv, ["appletv", "roku", "chromecast", "bravia", "webos", "tizen", "shield", "firetv", "smarttv", "television"]),
        (.console, ["nintendo", "playstation", "ps4", "ps5", "xbox", "steamdeck"]),
        (.printer, ["printer", "laserjet", "officejet", "deskjet", "envy", "epson", "brother", "canon", "lexmark", "kyocera"]),
        (.camera, ["camera", "ipcam", "webcam", "reolink", "hikvision", "doorbell", "dahua"]),
        (.storage, ["synology", "diskstation", "qnap", "truenas", "readynas", "mycloud", "nas"]),
        (.watch, ["watch", "applewatch"]),
        (.phone, ["iphone", "ipad", "pixel", "galaxy", "android", "oneplus", "phone"]),
        (.home, ["hue", "shelly", "tasmota", "espressif", "esp32", "esp8266", "nest", "homeassistant", "tado", "tradfri", "ikea", "netatmo", "tuya"]),
        (.server, ["server", "srv", "proxmox", "esxi", "unraid", "raspberry", "raspberrypi", "homeserver"]),
        (.laptop, ["macbook", "laptop", "notebook", "thinkpad", "surface", "latitude", "elitebook", "zenbook"]),
        (.computer, ["imac", "macmini", "macstudio", "macpro", "desktop", "workstation", "pc"]),
        (.networkSwitch, ["switch", "catalyst", "procurve", "usw"]),
        (.router, ["router", "gateway", "fritz", "ubiquiti", "unifi", "mikrotik", "openwrt", "accesspoint", "uap"]),
    ]

    /// - Parameter clues: Whatever is known about the device, in any order.
    static func guess(from clues: [String?], isGateway: Bool, isOwn: Bool, hasPrivateAddress: Bool) -> DeviceKind {
        if isOwn { return .thisMac }
        if isGateway { return .router }
        // Whole words only: "annas-macbook" is a computer, not network storage. A long word may
        // have something after it ("macbookpro"), a short one has to stand alone.
        let words = clues.compactMap { $0?.lowercased() }.joined(separator: " ").split { !$0.isLetter && !$0.isNumber }
        func matches(_ hint: String) -> Bool {
            words.contains { hint.count > 4 ? $0.hasPrefix(hint) : $0 == hint }
        }
        if let hit = hints.first(where: { $0.words.contains(where: matches) }) { return hit.kind }
        return hasPrivateAddress ? .hidden : .unknown
    }
}

/// A device on the network, with everything that could be found out about it without asking it
/// for anything but its name.
public struct Device: Identifiable, Equatable, Sendable {
    public var id: String { mac }
    public let mac: String
    public let ip: String
    /// The name it goes by on the network.
    public var name: String?
    /// Who built it, from the hardware address. Nil for private addresses and unknown makers.
    public var vendor: String?
    /// What it announces itself as to media players, if it does.
    public var announcement: String?
    public var kind: DeviceKind
    /// Never seen on this Mac before this look.
    public var isNew = false

    public init(mac: String, ip: String, name: String? = nil, vendor: String? = nil, announcement: String? = nil, kind: DeviceKind = .unknown, isNew: Bool = false) {
        self.mac = mac
        self.ip = ip
        self.name = name
        self.vendor = vendor
        self.announcement = announcement
        self.kind = kind
        self.isNew = isNew
    }

    /// What to call it: its own name, else its maker, else what it is.
    public var title: String {
        name ?? vendor.map { "\($0) device" } ?? kind.title
    }
}

/// Who built a device, looked up in a list of makers that is already on this Mac: the one that
/// comes with nmap or with Wireshark. Forcequitter ships none, so there is nothing to keep up to
/// date; without such a list devices simply have no maker.
public enum Vendors {
    public static let lists = ["/opt/homebrew/share/nmap/nmap-mac-prefixes", "/usr/local/share/nmap/nmap-mac-prefixes",
                        "/opt/homebrew/share/wireshark/manuf", "/usr/local/share/wireshark/manuf",
                        "/Applications/Wireshark.app/Contents/Resources/share/wireshark/manuf"]

    /// - Returns: The maker of each address that has one, by address.
    public static func lookup(_ macs: [String], in paths: [String] = lists) -> [String: String] {
        let wanted = Dictionary(grouping: macs) { $0.replacingOccurrences(of: ":", with: "").prefix(6).uppercased() }
        guard !wanted.isEmpty, let path = paths.first(where: { FileManager.default.isReadableFile(atPath: $0) }),
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        var found: [String: String] = [:], open = Set(wanted.keys)
        // One pass over the list, keeping only what was asked for: the megabyte is not kept.
        text.enumerateLines { line, stop in
            guard let entry = entry(in: line), open.remove(entry.prefix) != nil else { return }
            wanted[entry.prefix]?.forEach { found[$0] = entry.maker }
            stop = open.isEmpty
        }
        return found
    }

    /// Reads a line of either list: "A4B1C1 Maker Name" or "A4:B1:C1<tab>Short<tab>Maker Name".
    static func entry(in line: String) -> (prefix: String, maker: String)? {
        guard !line.hasPrefix("#"), let gap = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
        let prefix = line[..<gap].replacingOccurrences(of: ":", with: "").uppercased()
        guard prefix.count == 6, prefix.allSatisfy(\.isHexDigit) else { return nil }
        let fields = line[gap...].split(separator: "\t", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let maker = fields.last, !maker.isEmpty else { return nil }
        return (prefix, String(maker.prefix(60)))
    }
}

/// The devices this Mac has seen before, so that a new one stands out.
public struct Acquaintances: Codable, Equatable, Sendable {
    /// When each hardware address was first seen.
    public var firstSeen: [String: Date] = [:]

    public init() {}

    /// Marks the devices that were never seen before and remembers them. On the very first look
    /// everything would be new, which says nothing, so nothing is marked.
    public mutating func meet(_ devices: [Device], at date: Date) -> [Device] {
        let isFirstLook = firstSeen.isEmpty
        return devices.map { device in
            var device = device
            device.isNew = !isFirstLook && firstSeen[device.mac] == nil && device.kind != .thisMac
            if firstSeen[device.mac] == nil { firstSeen[device.mac] = date }
            return device
        }
    }
}

/// What a look at the network came back with.
public enum Look: Equatable, Sendable {
    /// The Mac is on no network.
    case offline
    /// macOS did not let the app see its neighbours. Since macOS 15 that takes the user's yes
    /// under Privacy & Security › Local Network; without it even the table comes back empty.
    case blocked
    /// The user said yes, and macOS still did not hand the list over. The root helper can read
    /// it, if root access is on.
    case unread
    /// The devices, the router first and then by address.
    case devices([Device])
}

/// One look at the network.
public enum Radar {
    /// Everything a look needs from the outside. Replaced in tests.
    public struct World: Sendable {
        public var link: @Sendable () -> Link? = { Link.current() }
        public var knock: @Sendable ([String]) -> Void = { Probes.knock(on: $0) }
        public var wait: @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
        public var neighbors: @Sendable () -> [Neighbor] = { Neighbors.current() }
        public var names: @Sendable ([String]) -> [String: String] = { Probes.names(of: $0) }
        public var announcements: @Sendable () -> [String: String] = { Probes.announcements() }
        public var vendors: @Sendable ([String]) -> [String: String] = { Vendors.lookup($0) }
        /// Makes macOS put its question about the local network to the user.
        public var ask: @Sendable (String) -> Void = { Probes.ask($0) }
        /// Whether the user has opened the local network to this app.
        public var isOpen: @Sendable (String) -> Bool = { Probes.isLocalNetworkOpen(via: $0) }
        /// The neighbour table as the root helper reads it; empty without root access.
        public var helper: @Sendable () -> [Neighbor] = { [] }

        public init() {}
    }

    /// Looks around once. Takes two to three seconds and blocks, so not on the main thread.
    public static func scan(_ world: World = World()) -> Look {
        guard let link = world.link() else { return .offline }
        world.knock(link.hosts)
        // What answers the knock is in the table a moment later; the announcements are collected
        // in the meantime.
        let announcements = world.announcements()
        world.wait(0.4)
        var table = world.neighbors()
        // A Mac that is on a network always finds at least itself in the table. An empty one
        // means macOS did not hand it over.
        if table.isEmpty {
            let router = link.gateway ?? link.hosts.first ?? link.address
            guard world.isOpen(router) else {
                // The user has not said yes yet: asking through the system's own networking
                // layer is what brings the question up. Nothing is done behind their back.
                world.ask(router)
                return .blocked
            }
            // The user did say yes, and macOS still keeps the table from the app, as it does
            // for a build it has not caught up with. The helper may read it, and only in this
            // case: with the user's yes on record.
            table = world.helper()
            guard !table.isEmpty else { return .unread }
        }
        let neighbors = table.filter { $0.interface == link.interface }
        let names = world.names(neighbors.map(\.ip))
        let vendors = world.vendors(neighbors.filter { !$0.hasPrivateAddress }.map(\.mac))
        var seen = Set<String>()
        return .devices(neighbors.filter { seen.insert($0.mac).inserted }.map { neighbor in
            let isGateway = neighbor.ip == link.gateway, isOwn = neighbor.isOwn || neighbor.ip == link.address
            let name = names[neighbor.ip], vendor = vendors[neighbor.mac], announcement = announcements[neighbor.ip]
            return Device(mac: neighbor.mac, ip: neighbor.ip, name: name, vendor: vendor, announcement: announcement,
                          kind: DeviceKind.guess(from: [name, vendor, announcement], isGateway: isGateway, isOwn: isOwn, hasPrivateAddress: neighbor.hasPrivateAddress))
        }
        .sorted { lhs, rhs in
            let order: (Device) -> Int = { $0.kind == .router ? 0 : $0.kind == .thisMac ? 1 : 2 }
            return (order(lhs), Link.number(lhs.ip) ?? 0) < (order(rhs), Link.number(rhs.ip) ?? 0)
        })
    }
}

/// What the app may ask of the root helper for Radar: the neighbour table, and nothing else. The
/// app only asks once the user has opened the local network to it.
public enum RadarCall: HelperCall, Equatable {
    case neighbors

    public typealias Reply = [Neighbor]
    public static let namespace = "radar"

    /// Carries the call out. Runs inside the helper, as root.
    public func perform() -> [Neighbor] {
        Array(Neighbors.table().prefix(2048))
    }
}
