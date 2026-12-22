import BoostCore
import ForcequitterKit
import ModuleKit
import SwiftUI

/// Gives the app in front the machine: everything else is slowed down or frozen until it comes
/// to the front itself.
public enum BoostModule {
    public static let manifest = ModuleManifest(
        id: "boost", title: "Boost", symbol: "bolt",
        summary: "The app in front runs free, the rest waits",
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
        return Headline(title: front.map { "\($0.name) has the machine." } ?? "Boost is on.", detail: summary)
    }

    /// What the boost does to the others, in one line.
    var summary: String {
        let slowed = held.values.count { $0 == .background }, frozen = held.values.count { $0 == .frozen }
        var parts: [String] = []
        if slowed > 0 { parts.append("\(slowed) slowed") }
        if frozen > 0 { parts.append("\(frozen) frozen") }
        if !spared.isEmpty { parts.append("\(spared.count) spared") }
        if hasLiftedSaving { parts.append("Low Power Mode lifted") }
        return parts.isEmpty ? "Nothing else has to wait." : parts.joined(separator: ", ") + "."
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
