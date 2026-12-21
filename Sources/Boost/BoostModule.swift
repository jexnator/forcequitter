import BoostCore
import DesignKit
import ForcequitterKit
import ModuleKit
import SwiftUI

/// Gives the app in front the machine: everything else is slowed down or frozen until it comes
/// to the front itself.
public enum BoostModule {
    public static let manifest = ModuleManifest(
        id: "boost", title: "Boost", symbol: "bolt",
        summary: "The app in front gets the machine",
        reset: {
            // Whatever a run left held back is let go, even if the module is switched off.
            let store = Store<BoostSettings>(file: Files.home.appending(path: "boost.json"))
            store.load()?.ledger.release()
        }
    ) { BoostModel(context: $0) }
}

extension BoostModel: ForcequitterModule {
    public var headline: Headline {
        if let notice { return notice }
        guard isOn else {
            return Headline(title: userName.map { "Who gets the machine, \($0)?" } ?? "Who gets the machine?",
                            detail: "Boost lets the app in front run free and makes the rest wait.")
        }
        let slowed = held.values.count { $0 == .background }, frozen = held.values.count { $0 == .frozen }
        var parts: [String] = []
        if slowed > 0 { parts.append("\(slowed) slowed") }
        if frozen > 0 { parts.append("\(frozen) frozen") }
        if !spared.isEmpty { parts.append("\(spared.count) spared for sound") }
        return Headline(title: front.map { "\($0.name) has the machine." } ?? "Boost is on.",
                        detail: parts.isEmpty ? "Nothing else is open." : parts.joined(separator: ", ") + ".")
    }

    public var isSearchable: Bool { false }

    public var states: [ActiveState] {
        isOn ? [ActiveState(id: "boost", symbol: "bolt.fill", title: "Boost") { [weak self] in self?.setOn(false) }] : []
    }

    public func view() -> AnyView {
        AnyView(BoostView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        [Command(id: "boost.toggle", title: isOn ? "End boost" : "Boost the app in front", detail: isOn ? nil : "The rest waits its turn",
                 icon: .symbol("bolt")) { [weak self] in
            guard let self else { return }
            setOn(!isOn)
        }]
    }
}

struct BoostView: View {
    let model: BoostModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                // The headline says what Boost does; the row says what it does right now.
                ListRow(title: "Boost", detail: model.isOn ? model.front.map { "\($0.name) runs free" } ?? "On" : "Off, everything runs as usual",
                        detailTint: model.isOn ? Theme.accent : Theme.tertiary) { SymbolIcon("bolt") } trailing: {
                    Toggle("Boost", isOn: Binding(get: { model.isOn }, set: { model.setOn($0) })).toggleStyle(SwitchStyle())
                }
                if model.world.energy.hasHigh {
                    ListRow(title: "High Power Mode", detail: "While the boost lasts") { SymbolIcon("flame") } trailing: {
                        Toggle("High Power Mode", isOn: Binding(get: { model.wantsHighPower }, set: { model.setWantsHighPower($0) })).toggleStyle(SwitchStyle())
                    }
                }
                SectionTitle("The rest, while it waits")
                if model.apps.isEmpty {
                    EmptyState("No other app is open.")
                }
                ForEach(model.apps) { app in
                    ListRow(title: app.name, detail: detail(for: app), detailTint: model.isOn && model.held[app.id] != nil ? Theme.accent : Theme.tertiary) {
                        FileIcon(app.path)
                    } trailing: {
                        Choice([(Rule.slow, "Slow"), (.freeze, "Freeze"), (.free, "Free")], selection: model.rule(for: app)) { model.setRule($0, for: app) }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
    }

    /// While a boost is on: what is happening to the app. Otherwise: what its rule means.
    /// A few words each, since the row shares its width with the three choices.
    private func detail(for app: BoostApp) -> String {
        if model.isOn {
            if app.id == model.front?.id { return "In front, runs free" }
            if model.spared.contains(app.id) { return "Has sound, spared" }
            switch model.held[app.id] {
            case .background: return "Slowed"
            case .frozen: return "Frozen"
            case nil: return "Left alone"
            }
        }
        switch model.rule(for: app) {
        case .slow: return "Will run slower"
        case .freeze: return "Will stop until used"
        case .free: return "Will be left alone"
        }
    }
}
