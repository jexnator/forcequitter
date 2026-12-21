import DesignKit
import ModuleKit
import RadarCore
import SwiftUI

/// Who else is on this network: every device that answers, what it most likely is, and which
/// ones were not there the last time.
public enum RadarModule {
    public static let manifest = ModuleManifest(
        id: "radar", title: "Radar", symbol: "dot.radiowaves.left.and.right",
        summary: "The devices on your network, and which ones are new"
    ) { RadarModel(context: $0) }
}

extension RadarModel: ForcequitterModule {
    public var headline: Headline {
        if let notice { return notice }
        if area == .speed { return speedHeadline }
        if let device = selection {
            // What is picked takes the headline.
            return Headline(title: renaming == device.id ? "What do you call it?" : device.title,
                            detail: renaming == device.id ? "↩ keeps the name, Esc leaves it." : Self.facts(about: device, isFenced: isFenced))
        }
        if isLooking, look == nil { return Headline(title: "Looking around.", detail: "Takes two or three seconds.") }
        switch look {
        case nil:
            return Headline(title: "Who is on this network?", detail: "One look tells.")
        case .offline:
            return Headline(title: "This Mac is on no network.", detail: "Nothing to look at.")
        case .blocked:
            return Headline(title: "macOS keeps the network to itself.", detail: "Allow it when macOS asks, or under Privacy & Security › Local Network.", isAlert: true,
                            offer: .init("Open settings") { [weak self] in self?.openSettings() })
        case .unread:
            return Headline(title: "macOS keeps the list to itself.", detail: "You allowed the network, yet the list of neighbours stays shut. With root access on, the helper reads it.",
                            isAlert: true)
        case .devices(let devices):
            let fresh = devices.count { $0.isNew }
            return Headline(title: devices.count == 1 ? "1 device on this network." : "\(devices.count) devices on this network.",
                            detail: fresh == 0 ? "None of them is new." : fresh == 1 ? "1 was not here the last time." : "\(fresh) were not here the last time.")
        }
    }

    /// What there is to say about a device in two lines: what it is, how quick, and whether it
    /// is shut out; under that what it announces, unless the first line needs the room of both.
    static func facts(about device: Device, isFenced: Bool) -> String {
        let waits = device.isBarred && !isFenced
        let facts = [device.title == device.kind.title ? nil : device.kind.title,
                     device.kind == .thisMac ? nil : device.latency.map { "answers in \(Latency.text($0))" } ?? "keeps silent",
                     device.isBarred ? (waits ? "shut out once root access is on" : "shut out") : nil].compactMap { $0 }.joined(separator: " · ")
        let announces = device.offers.isEmpty || waits ? nil : "Announces " + device.offers.prefix(3).joined(separator: ", ")
        return [facts, announces].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private var speedHeadline: Headline {
        switch phase {
        case .measuring(let down, let up):
            return Headline(title: up > down ? "Measuring the way up." : "Measuring the way down.", detail: "Against Apple's own measuring servers.")
        case .failed:
            return Headline(title: "The measurement did not finish.", detail: "No connection to the internet, or it was called off.", isAlert: true)
        case .idle:
            guard let speed else {
                return Headline(title: "How fast is this line?", detail: canMeasure ? "A measurement takes about twenty seconds." : "This macOS has no tool to measure with.")
            }
            let down = speed.down / 1_000_000
            guard let usual, usual > 0 else { return Headline(title: "\(Speed.number(speed.down)) down, \(Speed.number(speed.up)) up.", detail: "Megabits per second, measured \(Speed.age(speed.date, now: Date())).") }
            let change = Int(((down * 1_000_000 - usual) / usual * 100).rounded())
            return Headline(title: "\(Speed.number(speed.down)) down, \(Speed.number(speed.up)) up.",
                            detail: abs(change) < 8 ? "About what this line usually delivers." : change > 0 ? "\(change) % above what it usually delivers." : "\(-change) % below what it usually delivers.")
        }
    }

    public var scopes: [Scope] {
        Area.allCases.filter { $0 != .speed || canMeasure }.map { Scope(id: $0.rawValue, title: $0.title) }
    }

    public var scope: Scope.ID {
        get { area.rawValue }
        set {
            area = Area(rawValue: newValue) ?? .devices
            if area != .speed, look == nil { scan() }
        }
    }

    public var isSearchable: Bool { area != .speed }

    /// The text field at the bottom searches the devices, and takes a name while one is given.
    public var query: String {
        get { renaming == nil ? search : draft }
        set { if renaming == nil { search = newValue } else { draft = newValue } }
    }

    public var prompt: String {
        selection.flatMap { renaming == $0.id ? "A name for \($0.name ?? $0.vendor.map { "the \($0) device" } ?? "this device")" : nil } ?? "Search devices"
    }

    public func handle(_ key: Key) -> Bool {
        guard area == .devices else { return false }
        switch key {
        case .escape:
            // One layer at a time: the name that is being typed, then what is picked.
            if renaming != nil { stopRenaming() } else if selected != nil { select(selected) } else { return false }
        case .down, .up:
            let devices = self.devices
            guard !devices.isEmpty, renaming == nil else { return false }
            let index = devices.firstIndex { $0.id == selected }
            let next: Int = switch (key, index) {
            case (.down, let index?): min(index + 1, devices.count - 1)
            case (.up, let index?): max(index - 1, 0)
            case (.down, nil): 0
            default: devices.count - 1
            }
            if devices[next].id != selected { select(devices[next].id) }
        case .selectAll:
            return false
        }
        return true
    }

    public var actions: [Action] {
        if area == .devices, renaming != nil {
            return [Action(id: "radar.name", symbol: "checkmark", label: "Keep the name", role: .primary) { [weak self] in self?.keepName() }]
        }
        if area == .speed {
            return [isMeasuring
                ? Action(id: "radar.stop", symbol: "stop.fill", label: "Call the measurement off", role: .primary) { [weak self] in self?.cancelMeasure() }
                : Action(id: "radar.measure", symbol: "play.fill", label: "Measure the connection", role: .primary, isEnabled: canMeasure) { [weak self] in self?.measure() }]
        }
        let look = Action(id: "radar.look", symbol: "arrow.clockwise", label: "Look again", role: .primary, isEnabled: !isLooking) { [weak self] in self?.scan() }
        // With a device picked, Return asks it and ⌘Return looks closer: the keys reach what the
        // buttons under its row do. Looking again moves to the side.
        guard let device = selection, device.kind != .thisMac else { return [look] }
        return [Action(id: "radar.look", symbol: "arrow.clockwise", label: "Look again", role: .leading, isEnabled: !isLooking) { [weak self] in self?.scan() },
                Action(id: "radar.closer", symbol: "eye", label: "Look closer at \(device.title)", role: .secondary, isEnabled: !lookingCloser.contains(device.id)) { [weak self] in
                    self?.lookCloser(at: device)
                },
                Action(id: "radar.ping", symbol: "dot.radiowaves.right", label: "Ping \(device.title)", role: .primary, isEnabled: pinging?.isRunning != true) { [weak self] in
                    self?.ping(device)
                }]
    }

    public var states: [ActiveState] {
        var states: [ActiveState] = []
        if isMeasuring { states.append(ActiveState(id: "radar.speed", symbol: "speedometer", title: "Measuring") { [weak self] in self?.cancelMeasure() }) }
        if isFenced {
            states.append(ActiveState(id: "radar.fence", symbol: "nosign", title: barredCount == 1 ? "1 device shut out" : "\(barredCount) devices shut out") { [weak self] in self?.letAllIn() })
        }
        return states
    }

    public func view() -> AnyView {
        AnyView(RadarView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        var commands = [Command(id: "radar.look", title: "Look at the network", detail: "Who is on it", icon: .symbol("dot.radiowaves.left.and.right"), opensModule: true) { [weak self] in
            self?.area = .devices
            self?.scan()
        }]
        if total > 0 {
            commands.append(Command(id: "radar.copy", title: "Copy the list of devices", detail: "As a table to paste", icon: .symbol("doc.on.doc")) { [weak self] in self?.copyList() })
        }
        if canMeasure {
            commands.append(Command(id: "radar.speed", title: "Measure the internet speed", detail: "Down, up and how it answers under load", icon: .symbol("speedometer"), opensModule: true) { [weak self] in
                self?.area = .speed
                self?.measure()
            })
        }
        return commands
    }
}

/// Numbers of a measurement, the way they are said.
enum Speed {
    /// Megabits per second: one decimal below ten, none above.
    static func number(_ bits: Double) -> String {
        let megabits = bits / 1_000_000
        return megabits < 10 ? String(format: "%.1f", megabits) : String(Int(megabits.rounded()))
    }

    static func age(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        if minutes < 60 * 36 { return "\(minutes / 60) h ago" }
        return "\(minutes / 1440) days ago"
    }
}

struct RadarView: View {
    let model: RadarModel

    var body: some View {
        if model.area == .speed {
            SpeedView(model: model)
        } else {
            DevicesView(model: model)
        }
    }
}

/// The dial, what the numbers mean, and how today compares.
