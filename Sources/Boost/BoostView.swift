import BoostCore
import DesignKit
import SwiftUI

struct BoostView: View {
    let model: BoostModel

    @State private var showsMenuBar: Bool

    init(model: BoostModel, showsMenuBar: Bool = false) {
        self.model = model
        _showsMenuBar = State(initialValue: showsMenuBar)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ListRow(title: "Boost", detail: model.isOn ? "Until you switch it off, or quit Forcequitter" : prospect,
                        detailTint: model.isOn ? Theme.accent : Theme.tertiary) { SymbolIcon("bolt") } trailing: {
                    Toggle("Boost", isOn: Binding(get: { model.isOn }, set: { model.setOn($0) })).toggleStyle(SwitchStyle())
                }
                CoreCard(model: model).padding(.horizontal, 4).padding(.vertical, 6)
                if model.world.hasFans {
                    ListRow(title: "Fans ahead of the heat", detail: model.hasAir ? "Air from 50° on, until the boost ends" : "More air while the boost lasts",
                            detailTint: model.hasAir ? Theme.accent : Theme.tertiary) { SymbolIcon("fanblades") } trailing: {
                        Toggle("Fans ahead of the heat", isOn: Binding(get: { model.wantsAir }, set: { model.setWantsAir($0) })).toggleStyle(SwitchStyle())
                    }
                }
                if model.world.energy.hasHigh {
                    ListRow(title: "High Power Mode", detail: "While the boost lasts") { SymbolIcon("flame") } trailing: {
                        Toggle("High Power Mode", isOn: Binding(get: { model.wantsHighPower }, set: { model.setWantsHighPower($0) })).toggleStyle(SwitchStyle())
                    }
                }
                SectionTitle("When it is not in front")
                Text("Slow keeps it running\(model.cores?.isMixed == false ? "" : " on the slow cores"), last in line for disk and network. Freeze stops it until you use it.")
                    .font(.system(size: 11)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.bottom, 4)
                let apps = model.apps.filter { !$0.isInMenuBar }, menuBar = model.apps.filter(\.isInMenuBar)
                if apps.isEmpty { EmptyState("No other app is open.") }
                ForEach(apps) { row($0) }
                if !menuBar.isEmpty {
                    Button { showsMenuBar.toggle() } label: {
                        ListRow(title: "In the menu bar", detail: summary(of: menuBar)) { SymbolIcon("menubar.rectangle") } trailing: { UnfoldMark(isOpen: showsMenuBar) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyTarget(.rounded(12), activate: { showsMenuBar.toggle() })
                    if showsMenuBar { ForEach(menuBar) { row($0) } }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .animation(.easeOut(duration: 0.25), value: model.apps.map(\.pid))
            .animation(.easeOut(duration: 0.18), value: showsMenuBar)
        }
    }

    /// What switching it on would do right now, which is the best reason to do it or to leave it.
    private var prospect: String {
        guard let rest = model.rest else { return "Off, everything runs as usual" }
        return rest < 0.1 ? "Off. The rest hardly takes anything" : "Would free \(String(format: "%.1f", rest)) \(model.cores?.isMixed == false ? "" : "fast ")cores right now"
    }

    private func row(_ app: BoostApp) -> some View {
        ListRow(title: app.name, detail: detail(for: app), detailTint: model.held[app.pid] != nil ? Theme.accent : Theme.tertiary) {
            FileIcon(app.path)
        } trailing: {
            Choice([(Rule.slow, "Slow"), (.freeze, "Freeze"), (.free, "Free")], selection: model.rule(for: app)) { model.setRule($0, for: app) }
        }
    }

    private func summary(of apps: [BoostApp]) -> String {
        let bound = apps.count { model.rule(for: $0) != .free }
        let count = apps.count == 1 ? "1 app" : "\(apps.count) apps"
        return bound == 0 ? "\(count), left alone" : "\(count), \(bound) of them \(bound == 1 ? "waits" : "wait")"
    }

    /// What happens to the app right now, and what it takes of the fast cores. A few words, since
    /// the row shares its width with the three choices.
    private func detail(for app: BoostApp) -> String {
        let share = model.cores?.families[app.pid].flatMap { $0 >= 0.05 ? String(format: "%.1f cores", $0) : nil }
        let state: String? = app.pid == model.front?.pid ? "In front" : !model.isOn ? nil
            : model.held[app.pid] == .frozen ? "Frozen" : model.held[app.pid] == .background ? "Slowed"
            : model.spared[app.pid] == .sound ? "Has sound, spared" : model.spared[app.pid] == .keys ? "Handles keys, spared" : nil
        // The reason for sparing it fills the row.
        if model.spared[app.pid] != nil, let state { return state }
        let parts = [state, share].compactMap { $0 }
        return parts.isEmpty ? model.cores == nil ? "–" : "Idle" : parts.joined(separator: ", ")
    }
}

/// Who has the fast cores: the answer to the question in the headline, and the proof of what a
/// boost does.
private struct CoreCard: View {
    let model: BoostModel

    var body: some View {
        Readout(title: model.cores.map { $0.isMixed ? "Fast cores" : "Cores" } ?? "Fast cores", value: model.cores.map { "\(figure($0.busy)) of \($0.count) busy" } ?? "–") {
            VStack(spacing: 7) {
                bar(model.front?.name ?? "In front", model.front.flatMap { front in model.cores.map { $0.families[front.pid] ?? 0 } }, isLead: true)
                bar("The rest", model.rest, before: model.restBefore)
                bar("macOS and others", others)
            }
            .padding(.top, 2)
        }
    }

    /// Everything that is neither in front nor waits: macOS, and what is left alone.
    private var others: Double? {
        guard let cores = model.cores, let rest = model.rest else { return nil }
        return max(cores.busy - rest - (model.front.flatMap { cores.families[$0.pid] } ?? 0), 0)
    }

    private func bar(_ title: String, _ value: Double?, before: Double? = nil, isLead: Bool = false) -> some View {
        let count = Double(max(model.cores?.count ?? 1, 1)), won = max((before ?? 0) - (value ?? 0), 0)
        return HStack(spacing: 10) {
            Text(title).font(.system(size: 12, weight: isLead ? .medium : .regular)).foregroundStyle(isLead ? Theme.primary : Theme.secondary)
                .lineLimit(1).truncationMode(.tail).frame(width: 112, alignment: .leading)
            Meter((value ?? 0) / count, tint: isLead ? Theme.signal : Theme.tertiary, then: won / count)
            HStack(spacing: 4) {
                if let value, won >= 0.05 { Text("\(figure(value + won)) →").foregroundStyle(Theme.tertiary) }
                Text(value.map(figure) ?? "–").foregroundStyle(Theme.secondary)
            }
            // The bars are compared with each other, so all of them get the same room.
            .font(.system(size: 12).monospacedDigit()).fixedSize().frame(width: model.restBefore == nil ? 22 : 58, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func figure(_ cores: Double) -> String { String(format: "%.1f", cores) }
}
