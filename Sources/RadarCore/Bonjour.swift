import Darwin
import dnssd
import Foundation

/// What a device announces about itself over Bonjour, the way it does for every app that looks
/// for a printer, a speaker or a shared folder.
public struct Offer: Equatable, Sendable {
    /// The name its owner gave it, if what it announces carries one.
    public var name: String?
    /// The model it says it is, e.g. "Mac15,6".
    public var model: String?
    /// What it offers, in words anybody understands.
    public var says: [String] = []
    /// What kind of device offers that. Nil if it does not tell.
    public var kind: DeviceKind?

    public init(name: String? = nil, model: String? = nil, says: [String] = [], kind: DeviceKind? = nil) {
        self.name = name
        self.model = model
        self.says = says
        self.kind = kind
    }

    /// The name and the model as words the list of hints can read: "iMac21,1" is an "iMac", and
    /// a "Fire TV Stick" is a "firetv".
    var clues: [String?] {
        [name, model, model.map { String($0.prefix { $0.isLetter }) }, model.map { $0.filter { !$0.isWhitespace } }]
    }
}

/// One service one device announces, with the address it is offered at.
struct Heard: Equatable, Sendable {
    var address: String
    /// E.g. "_airplay._tcp".
    var type: String
    /// The name of this one offer, e.g. "Living Room".
    var instance: String
    /// What it says about itself along with it. Only the keys in `Bonjour.facts`.
    var facts: [String: String] = [:]
}

/// Listens to what the devices on the network announce. Nothing is asked of a device and nothing
/// is connected to: the questions go to the whole network, as they do from every Mac all day.
public enum Bonjour {
    /// The kinds of service that are listened for, and what each is in words anybody understands:
    /// the same words a closer look uses, so that what is announced can be opened like what is
    /// found. Nil for one that only tells what a device is. Asked for by name: macOS hands an app only
    /// the kinds it has declared, so the same list stands in the app's Info.plist under
    /// NSBonjourServices.
    private static let known: [(type: String, title: String?)] = [
        ("_airplay._tcp", "AirPlay"), ("_raop._tcp", "AirPlay"), ("_googlecast._tcp", "Google Cast"), ("_spotify-connect._tcp", "Spotify Connect"),
        ("_sonos._tcp", "Sonos"), ("_rfb._tcp", "Screen sharing"), ("_smb._tcp", "File sharing"), ("_afpovertcp._tcp", "File sharing (older Macs)"),
        ("_nfs._tcp", "NFS"), ("_ssh._tcp", "Remote login"), ("_adisk._tcp", "Time Machine"), ("_ipp._tcp", "Printing"),
        ("_ipps._tcp", "Printing"), ("_printer._tcp", "Printing"), ("_pdl-datastream._tcp", "Printing"), ("_uscan._tcp", "Scanning"),
        ("_hap._tcp", "HomeKit"), ("_hue._tcp", "Hue"), ("_matter._tcp", "Matter"), ("_esphomelib._tcp", "ESPHome"), ("_shelly._tcp", "Shelly"),
        ("_home-assistant._tcp", "Home Assistant"), ("_axis-video._tcp", "Video stream"), ("_kdeconnect._udp", "KDE Connect"),
        ("_companion-link._tcp", nil), ("_mediaremotetv._tcp", nil), ("_androidtvremote2._tcp", nil), ("_workstation._tcp", nil), ("_airport._tcp", nil),
        ("_apple-mobdev2._tcp", nil),
    ]

    /// The kinds of service whose offers carry the name of the device, the ones that name it
    /// best first: what a person's own device announces before what a thing in the house does.
    private static let naming = [
        "_companion-link._tcp", "_airplay._tcp", "_mediaremotetv._tcp", "_androidtvremote2._tcp", "_rfb._tcp", "_smb._tcp", "_afpovertcp._tcp", "_ssh._tcp",
        "_adisk._tcp", "_workstation._tcp", "_airport._tcp", "_ipp._tcp", "_ipps._tcp", "_printer._tcp", "_pdl-datastream._tcp", "_hap._tcp",
        "_esphomelib._tcp", "_shelly._tcp", "_home-assistant._tcp", "_axis-video._tcp", "_raop._tcp",
    ]

    /// The kinds of service that are listened for.
    public static var types: [String] { known.map(\.type) }

    /// What is kept of what a device says along with an offer: its model and the name people
    /// gave it, the parts of AirPlay it speaks, and what kind of thing it says it is.
    static let facts: Set<String> = ["model", "am", "md", "ty", "fn", "features", "ci", "name", "type"]

    // MARK: Reading

    /// What each address offers, from everything that was heard.
    static func gather(_ heard: [Heard]) -> [String: Offer] {
        Dictionary(grouping: heard, by: \.address).mapValues(offer)
    }

    private static func offer(from heard: [Heard]) -> Offer {
        let types = Set(heard.map(\.type))
        func fact(_ key: String) -> String? { heard.lazy.compactMap { $0.facts[key] }.first }
        // KDE Connect says in so many words what the device is called and what it is; the same
        // two words mean other things elsewhere, so they are read from it alone.
        let connect = heard.first { $0.type == "_kdeconnect._udp" }?.facts
        var titles = Set<String>()
        // A name people gave it comes before the name of an offer. Of those the best one counts,
        // and only if it is the only one of its kind: two speakers at one address are somebody
        // speaking for others, and none of their names is the name of the device.
        let named = naming.lazy.compactMap { type -> String? in
            let names = Set(heard.filter { $0.type == type }.compactMap(name))
            return names.count == 1 ? names.first : nil
        }.first
        return Offer(name: (fact("fn") ?? connect?["name"]).flatMap(plain) ?? named,
                     model: ["model", "am", "md", "ty"].lazy.compactMap(fact).first,
                     says: known.filter { types.contains($0.type) }.compactMap(\.title).filter { titles.insert($0).inserted },
                     kind: kind(of: types, features: fact("features"), category: fact("ci"), said: connect?["type"]))
    }

    /// The name of the device in the name of an offer. Older AirPlay puts an address in front of
    /// it, a Linux machine its hardware address behind it.
    private static func name(of heard: Heard) -> String? {
        var name = Substring(heard.instance)
        if heard.type == "_raop._tcp", let mark = name.firstIndex(of: "@") { name = name[name.index(after: mark)...] }
        if heard.type == "_workstation._tcp", let mark = name.range(of: " [") { name = name[..<mark.lowerBound] }
        return plain(String(name))
    }

    /// What kind of device announces these services. The order is by how much a service gives
    /// away: nothing but a printer prints, while many things share files.
    private static func kind(of types: Set<String>, features: String?, category: String?, said: String?) -> DeviceKind? {
        func has(_ list: String...) -> Bool { !types.isDisjoint(with: list) }
        switch said?.lowercased() {
        case "desktop": return .computer
        case "laptop": return .laptop
        case "phone", "tablet": return .phone
        case "tv": return .tv
        default: break
        }
        if has("_ipp._tcp", "_ipps._tcp", "_printer._tcp", "_pdl-datastream._tcp", "_uscan._tcp") { return .printer }
        if has("_mediaremotetv._tcp", "_androidtvremote2._tcp", "_googlecast._tcp") { return .tv }
        if has("_sonos._tcp") { return .speaker }
        // AirPlay is spoken by screens and by speakers; which of the two, the device says itself.
        if has("_airplay._tcp"), let showsPictures = showsPictures(features) { return showsPictures ? .tv : .speaker }
        if has("_spotify-connect._tcp", "_raop._tcp") { return .speaker }
        if has("_axis-video._tcp") { return .camera }
        if has("_hap._tcp"), let category = category.flatMap({ Int($0) }) {
            // The kinds of accessory HomeKit knows that are something else than a thing in a home.
            switch category {
            case 17, 18: return .camera
            case 26: return .speaker
            case 31: return .tv
            default: return .home
            }
        }
        if has("_hap._tcp", "_hue._tcp", "_matter._tcp", "_esphomelib._tcp", "_shelly._tcp", "_home-assistant._tcp") { return .home }
        if has("_airport._tcp") { return .router }
        if has("_adisk._tcp") { return .storage }
        if has("_workstation._tcp", "_rfb._tcp", "_ssh._tcp") { return .computer }
        if has("_smb._tcp", "_afpovertcp._tcp", "_nfs._tcp") { return .storage }
        if has("_apple-mobdev2._tcp") { return .phone }
        return nil
    }

    /// Whether an AirPlay device takes pictures as well as sound: the lowest of the bits it lists
    /// what it can do in, e.g. "0x5A7FFFF7,0x1E". Nil if it does not say.
    static func showsPictures(_ features: String?) -> Bool? {
        guard let first = features?.split(separator: ",").first?.lowercased(), first.hasPrefix("0x"), let bits = UInt64(first.dropFirst(2), radix: 16) else { return nil }
        return bits & 1 == 1
    }

    /// A name from a stranger, made safe to show: no control or direction marks, one line, and
    /// no longer than a name on a network can be.
    static func plain(_ text: String) -> String? {
        let kept = text.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: " "
            default: Character(scalar)
            }
        }
        let name = String(kept).split(separator: " ").joined(separator: " ")
        return name.isEmpty ? nil : String(name.prefix(63))
    }

    /// What a device says along with an offer, as it comes over the wire: one length byte, then
    /// "key=value", again and again. Only known keys are kept, and of their values only plain text.
    static func facts(in record: UnsafeBufferPointer<UInt8>) -> [String: String] {
        var found: [String: String] = [:], index = 0
        while index < record.count {
            let length = Int(record[index]), end = index + 1 + length
            guard end <= record.count else { break }
            let entry = record[(index + 1)..<end]
            index = end
            // An entry without a value says nothing here, and neither does an empty one.
            guard let split = entry.firstIndex(of: UInt8(ascii: "=")) else { continue }
            let key = String(decoding: entry[..<split], as: UTF8.self).lowercased()
            guard facts.contains(key), found[key] == nil, let value = plain(String(decoding: entry[(split + 1)...], as: UTF8.self)) else { continue }
            found[key] = value
        }
        return found
    }

    // MARK: Listening

    /// Listens for a moment and returns what each address offers. Blocks for that long, so not
    /// on the main thread. Nil if macOS says no: the user has not opened the local network to
    /// the app.
    public static func listen(for seconds: TimeInterval = 2) -> [String: Offer]? {
        let listener = Listener()
        guard listener.start(types) else { return [:] }
        // Nothing to wait for if macOS says no right away.
        let isDenied = listener.isDenied.wait(timeout: .now() + seconds) == .success
        let heard = listener.stop()
        return isDenied ? nil : gather(heard)
    }
}

/// One conversation with the system's Bonjour service: a question for each kind of service, and
/// for everything that answers, where it is and what it says about itself. Everything it keeps
/// is touched on its own queue only, which is also where the system calls back.
private final class Listener: @unchecked Sendable {
    /// One offer on its way from a name to an address. The system hands it back with each answer.
    final class Lead {
        unowned let listener: Listener
        let type: String
        let instance: String
        var facts: [String: String] = [:]
        var isResolved = false

        init(listener: Listener, type: String, instance: String = "") {
            self.listener = listener
            self.type = type
            self.instance = instance
        }

        var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

        static func from(_ context: UnsafeMutableRawPointer?) -> Lead? {
            context.map { Unmanaged<Lead>.fromOpaque($0).takeUnretainedValue() }
        }
    }

    /// Bounded: how many offers are followed is not for a stranger on the network to decide.
    private static let limit = 256
    private static let shared = DNSServiceFlags(kDNSServiceFlagsShareConnection)

    let isDenied = DispatchSemaphore(value: 0)
    private let queue = DispatchQueue(label: "radar.bonjour")
    private var connection: DNSServiceRef?
    /// Kept until the conversation is over: the system holds a bare pointer to each.
    private var leads: [Lead] = []
    private var heard: [Heard] = []

    func start(_ types: [String]) -> Bool {
        queue.sync {
            guard DNSServiceCreateConnection(&connection) == kDNSServiceErr_NoError, let connection else { return false }
            guard DNSServiceSetDispatchQueue(connection, queue) == kDNSServiceErr_NoError else {
                DNSServiceRefDeallocate(connection)
                self.connection = nil
                return false
            }
            for type in types {
                let lead = Lead(listener: self, type: type)
                var question: DNSServiceRef? = connection
                let result = DNSServiceBrowse(&question, Self.shared, 0, type, "local.", { _, flags, interface, error, name, _, domain, context in
                    guard let lead = Lead.from(context) else { return }
                    lead.listener.found(name.map { String(cString: $0) }, of: lead.type, in: domain.map { String(cString: $0) }, on: interface, flags: flags, error: error)
                }, lead.context)
                if result == kDNSServiceErr_NoError { leads.append(lead) }
            }
            return !leads.isEmpty
        }
    }

    /// Ends the conversation and returns what was heard. On the queue the system calls back on,
    /// as it asks for: nothing can arrive halfway through.
    func stop() -> [Heard] {
        let heard = queue.sync {
            if let connection { DNSServiceRefDeallocate(connection) }
            connection = nil
            return self.heard
        }
        // The leads go last, behind anything that was already lined up on the queue: the system
        // holds bare pointers to them, and an answer that is late must still find them.
        queue.async { [self] in leads.removeAll() }
        return heard
    }

    private func found(_ name: String?, of type: String, in domain: String?, on interface: UInt32, flags: DNSServiceFlags, error: DNSServiceErrorType) {
        guard error == kDNSServiceErr_NoError else {
            if Int(error) == kDNSServiceErr_PolicyDenied { isDenied.signal() }
            return
        }
        guard flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0, let name, let domain, let connection, leads.count < Self.limit else { return }
        let lead = Lead(listener: self, type: type, instance: name)
        var question: DNSServiceRef? = connection
        let result = DNSServiceResolve(&question, Self.shared, interface, name, type, domain, { _, _, interface, error, _, host, _, length, record, context in
            guard let lead = Lead.from(context), error == kDNSServiceErr_NoError, let host else { return }
            let facts = record.map { Bonjour.facts(in: UnsafeBufferPointer(start: $0, count: Int(length))) } ?? [:]
            lead.listener.resolved(lead, at: String(cString: host), on: interface, facts: facts)
        }, lead.context)
        if result == kDNSServiceErr_NoError { leads.append(lead) }
    }

    private func resolved(_ lead: Lead, at host: String, on interface: UInt32, facts: [String: String]) {
        // An offer is told again whenever it changes; where it is has been asked already.
        guard !lead.isResolved, let connection else { return }
        lead.isResolved = true
        lead.facts = facts
        var question: DNSServiceRef? = connection
        _ = DNSServiceGetAddrInfo(&question, Self.shared, interface, DNSServiceProtocol(kDNSServiceProtocol_IPv4), host, { _, _, _, error, _, address, _, context in
            guard let lead = Lead.from(context), error == kDNSServiceErr_NoError, let address, address.pointee.sa_family == sa_family_t(AF_INET) else { return }
            var name = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let text = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer -> String? in
                var host = pointer.pointee.sin_addr
                return inet_ntop(AF_INET, &host, &name, socklen_t(INET_ADDRSTRLEN)) == nil ? nil : String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
            if let text { lead.listener.located(lead, at: text) }
        }, lead.context)
    }

    private func located(_ lead: Lead, at address: String) {
        let record = Heard(address: address, type: lead.type, instance: lead.instance, facts: lead.facts)
        if !heard.contains(record) { heard.append(record) }
    }
}
