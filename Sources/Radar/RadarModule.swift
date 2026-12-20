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
        if isLooking, look == nil { return Headline(title: "Looking around.", detail: "Takes two or three seconds.") }
        switch look {
        case nil:
            return Headline(title: "Who is on this network?", detail: "One look tells.")
        case .offline:
            return Headline(title: "This Mac is on no network.", detail: "Nothing to look at.")
        case .blocked:
            return Headline(title: "macOS keeps the network to itself.", detail: "Allow it when macOS asks, or under Privacy & Security › Local Network.", isAlert: true,
                            offer: .init("Open settings") { [weak self] in self?.openSettings() })
        case .devices(let devices):
            let fresh = devices.count { $0.isNew }
            return Headline(title: devices.count == 1 ? "1 device on this network." : "\(devices.count) devices on this network.",
                            detail: fresh == 0 ? "None of them is new." : fresh == 1 ? "1 was not here the last time." : "\(fresh) were not here the last time.")
        }
    }

    public var scopes: [Scope] {
        Depth.allCases.map { Scope(id: $0.rawValue, title: $0 == .simple ? "Simple" : "Pro") }
    }

    public var scope: Scope.ID {
        get { depth.rawValue }
        set { depth = Depth(rawValue: newValue) ?? .simple }
    }

    public var query: String {
        get { search }
        set { search = newValue }
    }

    public var prompt: String { "Search devices" }

    public var actions: [Action] {
        [Action(id: "radar.look", symbol: "arrow.clockwise", label: "Look again", role: .primary, isEnabled: !isLooking) { [weak self] in self?.scan() }]
    }

    public func view() -> AnyView {
        AnyView(RadarView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        [Command(id: "radar.look", title: "Look at the network", detail: "Who is on it", icon: .symbol("dot.radiowaves.left.and.right"), opensModule: true) { [weak self] in
            self?.scan()
        }]
    }
}

struct RadarView: View {
    let model: RadarModel

    var body: some View {
        let devices = model.devices
        if devices.isEmpty {
            EmptyState(text)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(devices) { device in
                        ListRow(title: device.title, detail: detail(device), detailTint: device.isNew ? Theme.accent : Theme.tertiary) {
                            SymbolIcon(device.kind.symbol)
                        } trailing: {
                            if device.isNew { Tag("NEW") }
                        }
                        .contextMenu {
                            Button("Copy address") { model.copy(device.ip, as: "Address") }
                            Button("Copy hardware address") { model.copy(device.mac, as: "Hardware address") }
                        }
                        .help(device.announcement ?? device.kind.title)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
        }
    }

    private var text: String {
        if model.isLooking { return "Looking around." }
        if model.total > 0 { return "No match for “\(model.search)”." }
        switch model.look {
        case .blocked: return "Allow “Local Network” for Forcequitter, then look again."
        case .offline: return "No network, no neighbours."
        default: return "Nothing has answered yet."
        }
    }

    /// Simple says what it is. Pro adds where it is and who built it.
    private func detail(_ device: Device) -> String {
        switch model.depth {
        case .simple:
            return device.title == device.kind.title ? device.ip : device.kind.title
        case .pro:
            // The maker is not said twice where the title already is the maker.
            return [device.ip, device.mac, device.name == nil ? nil : device.vendor].compactMap { $0 }.joined(separator: " · ")
        }
    }
}
