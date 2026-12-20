import DesignKit
import ModuleKit
import ProcessesCore
import SwiftUI

/// The first module: shows what runs, force quits it and keeps blocked programs out.
public enum ProcessesModule {
    public static let manifest = ModuleManifest(
        id: "processes", title: "Processes", symbol: "xmark.octagon",
        summary: "Force quits programs and keeps blocked ones out",
        reset: { ProcessesModel.reset() }
    ) { ProcessesModel(context: $0) }
}

extension ProcessesModel: ForcequitterModule {
    public var headline: Headline {
        let banner = banner
        return Headline(title: banner.title, detail: banner.detail, isAlert: banner.isWarning,
                        offer: banner.reopen.map { url in Headline.Offer("Reopen") { [weak self] in self?.reopen(url) } })
    }

    public var scopes: [Scope] {
        Tab.allCases.map { Scope(id: String($0.rawValue), title: $0.title) }
    }

    public var scope: Scope.ID {
        get { String(tab.rawValue) }
        set { if let tab = Int(newValue).flatMap(Tab.init(rawValue:)) { self.tab = tab } }
    }

    public var prompt: String { tab == .blocked ? "Search blocked" : "Search" }

    public var actions: [Action] {
        [
            Action(id: "processes.add", symbol: "plus", label: "Block a program that is not running…", role: .leading) { [weak self] in self?.blockFromDisk() },
            Action(id: "processes.block", symbol: "nosign", label: "Block for good", role: .secondary, isEnabled: canAct) { [weak self] in self?.terminate(.block) },
            Action(id: "processes.quit", symbol: "xmark", label: "Force quit", role: .primary, isEnabled: canAct, count: selection.count) { [weak self] in
                self?.terminate(.quit)
            },
        ]
    }

    public func view() -> AnyView {
        AnyView(ProcessesView(model: self))
    }

    public func handle(_ key: Key) -> Bool {
        switch key {
        case .up(let extending): moveCursor(by: -1, extending: extending)
        case .down(let extending): moveCursor(by: 1, extending: extending)
        // Deliberately not "select the search text": the rows are what an action applies to.
        case .selectAll: selectAll()
        case .escape: return clearInput()
        }
        return true
    }

    /// Ways into the lists, and the programs that match. A program found here is only put under
    /// the highlight: ending it stays a second, deliberate keystroke.
    public func commands(matching query: String) -> [Command] {
        let places = Tab.allCases.map { tab in
            Command(id: "processes.show.\(tab.rawValue)", title: "Show \(["apps", "background programs", "system processes", "blocked programs"][tab.rawValue])",
                    icon: .symbol(tab.symbol), opensModule: true) { [weak self] in
                self?.query = ""
                self?.tab = tab
            }
        }
        let block = Command(id: "processes.add", title: "Block a program that is not running…", icon: .symbol("plus"), opensModule: true) { [weak self] in
            self?.blockFromDisk()
        }
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return places + [block] }
        var found: [Command] = []
        for program in programs where program.name.localizedCaseInsensitiveContains(needle) && found.count < 6 {
            found.append(Command(id: "processes.focus.\(program.id)", title: program.name,
                                 detail: program.processes.count == 1 ? "1 process" : "\(program.processes.count) processes",
                                 icon: .file(program.id), opensModule: true) { [weak self] in self?.focus(program) })
        }
        return found + places + [block]
    }
}

/// The module's content: what runs, or what is kept out.
struct ProcessesView: View {
    let model: ProcessesModel

    var body: some View {
        if model.tab == .blocked { BlockedList(model: model) } else { ProgramList(model: model) }
    }
}
