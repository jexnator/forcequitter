import DesignKit
import RadarCore
import SwiftUI

/// The network as a scope with this Mac in the middle, and under it the same devices as a list.
/// A device is picked in either; what can be done with it comes out under its row.
struct DevicesView: View {
    let model: RadarModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let devices = model.devices
        if case .blocked = model.look, devices.isEmpty {
            // The first look on a new Mac ends here: the way to the switch, step by step.
            ScrollView {
                GuideCard(symbol: "network", title: "Radar asks the devices around you", subtitle: "Local Network",
                          text: "It asks each one, and macOS lets an app do that only with your yes. The answers stay on this Mac.",
                          steps: ["Open Privacy & Security › Local Network", "Turn on Forcequitter", "Press ↻ below to look again"])
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        } else if devices.isEmpty {
            EmptyState(text)
        } else {
            VStack(spacing: 0) {
                // The scope stays where it is; the list moves under it. What is picked on the
                // scope is brought into view in the list, with what can be done with it.
                // While a device is picked the scope steps back a little: what can be done with
                // the device then fits under its row without scrolling.
                ScopeView(model: model, devices: devices)
                    .frame(height: model.selected == nil ? ScopeView.height : ScopeView.compactHeight)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.selected == nil)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(devices) { DeviceRow(model: model, device: $0).id($0.id) }
                            // With the details shown, the whole list can be taken along.
                            if model.settings.showsDetails, !devices.isEmpty {
                                PillButton("Copy the list") { model.copyList() }
                                    .help("Every device with its addresses, maker and answer time, as a table to paste")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.leading, 10)
                                    .padding(.top, 8)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 6)
                        .padding(.bottom, 10)
                    }
                    .onChange(of: model.selected) { _, picked in
                        guard let picked else { return }
                        withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(picked, anchor: .top) }
                    }
                    .onAppear { if let picked = model.selected { proxy.scrollTo(picked, anchor: .top) } }
                }
            }
        }
    }

    private var text: String {
        if model.isLooking { return "Looking around." }
        if model.total > 0 { return "No match for “\(model.search)”." }
        switch model.look {
        case .blocked: return "Allow “Local Network” for Forcequitter, then look again."
        case .unread: return "Unlock root access at the top right, then look again."
        case .offline: return "No network, no neighbours."
        default: return "Nothing has answered yet."
        }
    }
}

/// The scope. This Mac sits in the middle; every other device is a dot around it, the router at
/// twelve o'clock and the rest clockwise by address. How far out a dot sits is how long the
/// device took to answer, so what is near is quick. The outermost ring is for the ones that
/// keep silent. The beam only turns while the network is being looked at.
struct ScopeView: View {
    let model: RadarModel
    let devices: [Device]

    static let height: CGFloat = 236
    static let compactHeight: CGFloat = 192
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The rings, by how long an answer takes in milliseconds.
    private static let rings: [(milliseconds: Double, label: String)] = [(1, "1 ms"), (10, "10 ms"), (100, "100 ms")]

    /// How far from the middle a device sits, between 0 and 1, for the time it took to answer.
    /// Every ring is ten times the one before: a network has devices at a third of a
    /// millisecond and at a third of a second, and both have to fit.
    static func distance(for latency: TimeInterval?) -> Double {
        guard let latency else { return 1 }
        return min(max(0.34 + 0.27 * log10(max(latency * 1000, 0.01)), 0.17), 0.9)
    }

    /// Where each device goes: which way from the middle, in turns clockwise from twelve
    /// o'clock, and how far out.
    static func places(for devices: [Device]) -> [(device: Device, turn: Double, distance: Double)] {
        let others = devices.filter { $0.kind != .thisMac }
        return others.enumerated().map { index, device in (device, Double(index) / Double(max(others.count, 1)), distance(for: device.latency)) }
    }

    /// Where on a ring its word can stand without a dot sitting on it: the way from the middle,
    /// out of seventy-two, that is farthest from every dot. Nil if even that is too near.
    static func labelTurn(onRing ring: Double, among dots: [(turn: Double, distance: Double)], reach: CGFloat, clearance: CGFloat) -> Double? {
        func gap(_ turn: Double) -> CGFloat {
            let place = point(turn, ring, around: .zero, reach: reach)
            return dots.map { dot in
                let other = point(dot.turn, dot.distance, around: .zero, reach: reach)
                return hypot(place.x - other.x, place.y - other.y)
            }.min() ?? .infinity
        }
        // The upper right is tried first, where the eye starts: among equals the earliest wins.
        let best = (0..<72).map { Double($0) / 72 }.max { gap($0) < gap($1) - 0.01 } ?? 0
        return gap(best) >= clearance ? best : nil
    }

    /// The dots shrink as the network fills up, so that they never sit on each other.
    static func dot(for count: Int) -> CGFloat {
        count <= 12 ? 26 : count <= 22 ? 22 : count <= 36 ? 17 : 12
    }

    var body: some View {
        GeometryReader { geometry in
            content(in: geometry.size)
        }
        .overlay(alignment: .topTrailing) { details }
        .overlay(alignment: .topLeading) {
            // What the picture means, in the corner where no device ever sits.
            Text("Nearer answers faster.\nThe outer ring keeps silent.")
                .font(.system(size: 10))
                .foregroundStyle(Theme.tertiary.opacity(0.85))
                // In line with what the rows below begin with.
                .padding(.leading, 10)
                .padding(.top, 2)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Scope of the network")
    }

    /// A point on the scope: so many turns clockwise from twelve o'clock, so far out.
    private static func point(_ turn: Double, _ distance: Double, around center: CGPoint, reach: CGFloat) -> CGPoint {
        let angle = turn * 2 * .pi - .pi / 2
        return CGPoint(x: center.x + cos(angle) * reach * distance, y: center.y + sin(angle) * reach * distance)
    }

    private func content(in size: CGSize) -> some View {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let reach = min(size.width / 2 - 30, size.height / 2 - 12)
        let places = Self.places(for: devices)
        let dot = Self.dot(for: places.count)
        let picked = places.first { $0.device.id == model.selected }
        return ZStack {
            // A press on the dark of the scope lets go of what is picked.
            Color.clear.contentShape(Rectangle()).onTapGesture { if model.selected != nil { model.select(model.selected) } }
            rings(center: center, reach: reach, labels: Self.rings.map { ring in
                Self.labelTurn(onRing: Self.distance(for: ring.milliseconds / 1000), among: places.map { ($0.turn, $0.distance) }, reach: reach, clearance: dot / 2 + 16)
            })
            if model.isLooking { beam(center: center, reach: reach) }
            if let picked {
                Path { path in
                    path.move(to: center)
                    path.addLine(to: Self.point(picked.turn, picked.distance, around: center, reach: reach))
                }
                .stroke(Theme.accent.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            ForEach(places, id: \.device.id) { place in
                Blip(model: model, device: place.device, size: dot)
                    .position(Self.point(place.turn, place.distance, around: center, reach: reach))
            }
            home.position(center)
        }
    }

    /// The face of the scope: a soft light in the middle, the rings, and a scale around the rim.
    /// - Parameter labels: For each ring the way from the middle along which it says what it
    ///   stands for, where no dot sits on the word. Nil leaves the word out.
    private func rings(center: CGPoint, reach: CGFloat, labels: [Double?]) -> some View {
        Canvas { context, _ in
            func circle(_ radius: CGFloat) -> Path { Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)) }
            context.fill(circle(reach), with: .radialGradient(Gradient(colors: [Theme.accent.opacity(0.10), Theme.accent.opacity(0.02), .clear]), center: center, startRadius: 0, endRadius: reach))
            for (index, ring) in Self.rings.enumerated() {
                let radius = reach * Self.distance(for: ring.milliseconds / 1000)
                context.stroke(circle(radius), with: .color(Theme.primary.opacity(0.10)), lineWidth: 1)
                guard labels.indices.contains(index), let labelTurn = labels[index] else { continue }
                // The ring is broken where its word stands, as on a drawing.
                let place = Self.point(labelTurn, Self.distance(for: ring.milliseconds / 1000), around: center, reach: reach)
                let word = context.resolve(Text(ring.label).font(.system(size: 8.5, weight: .medium)).foregroundColor(Theme.tertiary))
                let size = word.measure(in: CGSize(width: 80, height: 20))
                context.fill(Path(roundedRect: CGRect(x: place.x - size.width / 2 - 3, y: place.y - size.height / 2 - 1, width: size.width + 6, height: size.height + 2), cornerRadius: 4), with: .color(Theme.canvas))
                context.draw(word, at: place, anchor: .center)
            }
            context.stroke(circle(reach), with: .color(Theme.primary.opacity(0.12)), lineWidth: 1)
            // A scale around the rim: a mark every ten degrees, a longer one at every hour.
            var marks = Path()
            for index in 0..<36 {
                let angle = Double(index) / 36 * 2 * .pi, length: CGFloat = index % 3 == 0 ? 5 : 2.5
                marks.move(to: CGPoint(x: center.x + cos(angle) * (reach + 3), y: center.y + sin(angle) * (reach + 3)))
                marks.addLine(to: CGPoint(x: center.x + cos(angle) * (reach + 3 + length), y: center.y + sin(angle) * (reach + 3 + length)))
            }
            context.stroke(marks, with: .color(Theme.primary.opacity(0.16)), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The beam: once around in two seconds, for as long as the look takes. Where movement is
    /// not wanted the scope simply glows.
    @ViewBuilder private func beam(center: CGPoint, reach: CGFloat) -> some View {
        let glow = AngularGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.72), .init(color: Theme.accent.opacity(0.34), location: 1)], center: .center)
        if reduceMotion {
            Circle().fill(Theme.accent.opacity(0.07)).frame(width: reach * 2, height: reach * 2).position(center).allowsHitTesting(false)
        } else {
            TimelineView(.animation) { timeline in
                Circle().fill(glow)
                    .frame(width: reach * 2, height: reach * 2)
                    .rotationEffect(.degrees(timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) * 180 - 90))
                    .position(center)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var home: some View {
        Image(systemName: "laptopcomputer")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.onSignal)
            .frame(width: 32, height: 32)
            .background(Theme.signal, in: Circle())
            .overlay(Circle().strokeBorder(Theme.canvas, lineWidth: 2))
            .help("This Mac")
            .accessibilityLabel("This Mac")
    }

    /// The switch for addresses and makers, small in the corner: it is set once and left.
    private var details: some View {
        HStack(spacing: 2) {
            Text("DETAILS").font(.system(size: 9.5, weight: .semibold)).tracking(0.7).foregroundStyle(Theme.tertiary)
            Toggle("Details", isOn: Binding(get: { model.settings.showsDetails }, set: { model.setDetails($0) }))
                .toggleStyle(SwitchStyle())
                .scaleEffect(0.68)
                .frame(width: 32, height: 20)
        }
        // The switch ends where the rows below end.
        .padding(.trailing, 6)
        .help("Addresses, makers and since when each device is known")
    }
}

/// One device on the scope.
private struct Blip: View {
    let model: RadarModel
    let device: Device
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isPicked = model.selected == device.id, isAsked = model.pinging?.device == device.id && model.pinging?.isRunning == true
        Button { model.select(device.id) } label: {
            ZStack {
                if isAsked, !reduceMotion { Ripple(size: size) }
                Circle().fill(isPicked ? Theme.signal : Theme.control)
                Circle().strokeBorder(isPicked ? Theme.canvas : device.isNew ? Theme.accent : Theme.primary.opacity(0.14), lineWidth: device.isNew && !isPicked ? 1.5 : 1)
                if size >= 16 {
                    Image(systemName: device.kind.symbol)
                        .font(.system(size: size * 0.46, weight: .medium))
                        .foregroundStyle(isPicked ? Theme.onSignal : device.isNew ? Theme.accent : Theme.secondary)
                }
                if device.isBarred {
                    // Shut out: struck through, the way a sign says no.
                    Capsule(style: .circular).fill(isPicked ? Theme.onSignal : Theme.accent).frame(width: size * 1.05, height: 1.5).rotationEffect(.degrees(-45))
                }
            }
            .frame(width: size, height: size)
            .opacity(device.isBarred && !isPicked ? 0.6 : 1)
            .scaleEffect(isPicked ? 1.18 : 1)
            // Small dots are still easy to hit.
            .padding(4)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("\(device.title) · \(answer)")
        .accessibilityLabel(device.title)
        .accessibilityValue("\(device.kind.title), \(answer)\(device.isBarred ? ", shut out" : "")")
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private var answer: String {
        device.latency.map { "answers in \(Latency.text($0))" } ?? "keeps silent"
    }
}

/// A ring that runs outward from a dot while its device is being asked.
private struct Ripple: View {
    let size: CGFloat
    @State private var isOut = false

    var body: some View {
        Circle().stroke(Theme.accent, lineWidth: 1.5)
            .frame(width: size, height: size)
            .scaleEffect(isOut ? 2.2 : 1)
            .opacity(isOut ? 0 : 0.9)
            .animation(.easeOut(duration: 0.7).repeatForever(autoreverses: false), value: isOut)
            .onAppear { isOut = true }
            .allowsHitTesting(false)
    }
}

/// One device in the list, and under it what can be done with it once it is picked.
private struct DeviceRow: View {
    let model: RadarModel
    let device: Device

    var body: some View {
        let isPicked = model.selected == device.id
        VStack(alignment: .leading, spacing: 0) {
            Button { model.select(device.id) } label: {
                ListRow(title: device.title, detail: detail, detailTint: device.isNew ? Theme.accent : Theme.tertiary, detailLines: model.settings.showsDetails ? 2 : 1, isLit: isPicked) {
                    SymbolIcon(device.kind.symbol)
                } trailing: {
                    HStack(spacing: 6) {
                        // With details the second line says "new today"; the room goes to the addresses.
                        if device.isNew, !model.settings.showsDetails { Tag("NEW") }
                        if device.isBarred {
                            Image(systemName: "nosign")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(model.isFenced ? Theme.accent : Theme.tertiary)
                                .help(model.isFenced ? "Shut out of this Mac" : "Shut out as soon as root access is on")
                                .accessibilityLabel(model.isFenced ? "Shut out" : "Shut out once root access is on")
                        }
                        if device.kind != .thisMac {
                            Text(device.latency.map(Latency.text) ?? "silent")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(device.latency == nil ? Theme.tertiary.opacity(0.7) : Theme.secondary)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Copy address") { model.copy(device.ip, as: "Address") }
                Button("Copy hardware address") { model.copy(device.mac, as: "Hardware address") }
            }
            .accessibilityAddTraits(isPicked ? .isSelected : [])
            if isPicked { strip.padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 10) }
        }
    }

    /// What it is. With details: where it is, which model it is or who built it, and since when
    /// it is known.
    private var detail: String {
        guard model.settings.showsDetails else {
            return device.title == device.kind.title ? device.ip : device.kind.title
        }
        let known = device.isNew ? "new today" : device.firstSeen.map { "since \($0.formatted(.dateTime.day().month(.abbreviated)))" }
        // Nothing is said twice: not the kind where the title already is the kind, and not the
        // maker where the title already is the maker.
        let kind = device.title == device.kind.title ? nil : device.kind.title
        let maker = device.label == nil && device.name == nil ? nil : device.vendor
        return [device.ip, device.mac].joined(separator: " · ") + "\n" + [kind, device.model ?? maker, known].compactMap { $0 }.joined(separator: " · ")
    }

    /// What can be done with the device, unfolded under it as a menu.
    private var strip: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The scope above leaves the list little room: the lines stand side by side.
            OptionMenu(choices, columns: 2)
            // The answers come in under the menu, which stays where it is while they do.
            if let pinging = model.pinging, pinging.device == device.id {
                Echoes(answers: pinging.answers, isRunning: pinging.isRunning).padding(.leading, 13)
            }
        }
    }

    private var choices: [Option] {
        var choices: [Option] = []
        if device.kind != .thisMac {
            let isAsking = model.pinging?.device == device.id && model.pinging?.isRunning == true
            choices.append(Option("Ping", symbol: "dot.radiowaves.left.and.right", note: isAsking ? "Asking…" : nil, help: "Asks it five times how long it takes to answer") {
                model.ping(device)
            })
            choices.append(Option("Look closer", symbol: "scope", note: model.lookingCloser.contains(device.id) ? "Looking…" : nil,
                                  help: "Finds out what it offers: a web page, file sharing, printing") { model.lookCloser(at: device) })
        }
        for service in model.doors(of: device) {
            choices.append(Option("Open \(service.title.lowercased())", symbol: Self.symbol(of: service), note: service.address(on: device.ip)?.absoluteString) {
                model.open(service, on: device)
            })
        }
        if device.canBeBarred {
            choices.append(Option(device.isBarred ? "Let in" : "Shut out", symbol: device.isBarred ? "checkmark.circle" : "nosign", isGrave: !device.isBarred) {
                model.bar(device, !device.isBarred)
            })
        }
        choices.append(Option(device.label == nil ? "Name it" : "Rename", symbol: "pencil") { model.startRenaming(device) })
        choices.append(Option("Copy address", symbol: "doc.on.doc", note: device.ip) { model.copy(device.ip, as: "Address") })
        return choices
    }

    /// A picture for what a service opens.
    private static func symbol(of service: Service) -> String {
        switch service.scheme {
        case "ssh": "terminal"
        case "smb", "afp": "folder"
        case "vnc": "rectangle.on.rectangle"
        default: "globe"
        }
    }
}

/// The answers of a device to a few questions in a row: a bar for each, as tall as the answer
/// took, and a gap where none came.
private struct Echoes: View {
    let answers: [TimeInterval?]
    let isRunning: Bool

    var body: some View {
        let slowest = max(answers.compactMap { $0 }.max() ?? 0, 0.0005)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<5, id: \.self) { index in
                let answer = answers.indices.contains(index) ? answers[index] : nil
                let isMissing = answers.indices.contains(index) && answer == nil
                Capsule(style: .circular)
                    .fill(answer == nil ? Theme.tertiary.opacity(isMissing ? 0.5 : 0.18) : Theme.accent)
                    .frame(width: 4, height: answer.map { 5 + 13 * CGFloat($0 / slowest) } ?? 4)
            }
        }
        .frame(height: 28, alignment: .bottom)
        .padding(.bottom, 5)
        .padding(.horizontal, 2)
        .accessibilityElement()
        .accessibilityLabel(isRunning ? "Asking" : "\(answers.compactMap { $0 }.count) of \(answers.count) answered")
    }
}
