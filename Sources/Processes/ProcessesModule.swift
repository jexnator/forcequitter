import DesignKit
import ModuleKit
import ProcessesCore
import SwiftUI

/// The first module: shows what runs, force quits it and keeps blocked programs out.
public enum ProcessesModule {
    public static let manifest = ModuleManifest(
        id: "processes", title: "Processes", symbol: "xmark.octagon",
        summary: "Force quit, block and start again",
        reset: { ProcessesModel.reset() }
    ) { ProcessesModel(context: $0) }
}

extension ProcessesModel: ForcequitterModule {
    public var headline: Headline {
        let banner = banner
        return Headline(title: banner.title, detail: banner.detail, isAlert: banner.isWarning, offer: offer)
    }

    public var scopes: [Scope] {
        Tab.allCases.map { Scope(id: String($0.rawValue), title: $0.title) }
    }

    public var scope: Scope.ID {
        get { String(tab.rawValue) }
        set { if let tab = Int(newValue).flatMap(Tab.init(rawValue:)) { self.tab = tab } }
    }

    public var prompt: String { tab == .blocked ? "Search blocked" : tab == .ended ? "Search ended" : "Search" }

    /// Quitting and blocking act on ticked rows, which only the running lists have: the lists
    /// of what is blocked and what ended carry their own button in each row instead.
    public var actions: [Action] {
        let add = Action(id: "processes.add", symbol: "plus", label: "Block a program that is not running…", role: .leading) { [weak self] in self?.blockFromDisk() }
        switch tab {
        case .blocked: return [add]
        // Everything that was sent away for a while, back at once.
        case .ended where ended.count > 1:
            return [Action(id: "processes.restart", symbol: "arrow.counterclockwise", label: "Start all again", role: .primary, isEnabled: !isBusy, count: ended.count) { [weak self] in
                self.map { $0.startAgain($0.ended) }
            }]
        case .ended: return []
        case .apps, .background, .system:
            return [
                add,
                Action(id: "processes.block", symbol: "nosign", label: "Block for good", role: .secondary, isEnabled: canAct) { [weak self] in self?.terminate(.block) },
                Action(id: "processes.quit", symbol: "xmark", label: "Force quit", role: .primary, isEnabled: canAct, count: selection.count) { [weak self] in
                    self?.terminate(.quit)
                },
            ]
        }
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

    public var example: String? { "quit mail" }

    /// What runs can be found while another module is on screen: read once, when something is
    /// first typed, and let go of when the palette closes.
    public func seek(_ query: String?) {
        lookOnce(query.map { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? false)
    }

    /// "quit mail", "kill mail" and "block mail": whoever types the verb means it, so these act at once.
    private static func order(in query: String) -> (verb: String, verdict: Verdict, name: String)? {
        let words = query.split(separator: " ", maxSplits: 1).map(String.init)
        guard words.count == 2, let verdict = ["quit": Verdict.quit, "kill": .quit, "block": .block][words[0].lowercased()] else { return nil }
        return (words[0].capitalized, verdict, words[1])
    }

    /// Ways into the lists, and the programs that match. A program found by its name alone is only
    /// put under the highlight: ending it stays a second, deliberate keystroke.
    public func commands(matching query: String) -> [Command] {
        let places = Tab.allCases.map { tab in
            Command(id: "processes.show.\(tab.rawValue)", title: "Show \(["apps", "background programs", "system processes", "blocked programs", "ended programs"][tab.rawValue])",
                    icon: .symbol(tab.symbol), opensModule: true) { [weak self] in
                self?.query = ""
                self?.tab = tab
            }
        }
        let block = Command(id: "processes.add", title: "Block a program that is not running…", icon: .symbol("plus"), opensModule: true) { [weak self] in
            self?.blockFromDisk()
        }
        // What was force quit can be started again from here, services and all.
        let again = ended.map { entry in
            Command(id: "processes.restart.\(entry.id)", title: "Start \(entry.name) again", detail: Self.summary(of: entry), icon: .file(entry.id), opensModule: true) { [weak self] in
                self?.query = ""
                self?.tab = .ended
                self?.startAgain([entry])
            }
        }
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return again + places + [block] }
        // Apps before what runs behind them, and what ships with macOS last.
        let ordered = programs.sorted { ($0.kind.rawValue, $0.name) < ($1.kind.rawValue, $1.name) }
        var found = ordered.map { program in
            Command(id: "processes.focus.\(program.id)", title: program.name, detail: "Shows it, to quit or block", icon: .file(program.id), opensModule: true) { [weak self] in
                self?.focus(program)
            }
        }
        if let order = Self.order(in: needle) {
            found += ordered.filter { !$0.isProtected && !(order.verdict == .block && $0.isSystem) }.map { program in
                let count = program.processes.count, detail = order.verdict == .block ? "Stops it whenever it starts" : count == 1 ? "Ends its process" : "Ends all \(count) processes"
                return Command(id: "processes.\(order.verdict.rawValue).\(program.id)", title: "\(order.verb) \(program.name)", detail: detail, icon: .file(program.id), opensModule: true) { [weak self] in
                    self?.terminate(order.verdict, [program])
                }
            }
        }
        return Array(Command.ranked(found, for: needle).prefix(6)) + again + places + [block]
    }

    /// What went with a program, in a few words: "3 processes, 2 services".
    static func summary(of entry: Ended) -> String {
        let processes = entry.processes == 1 ? "1 process" : "\(entry.processes) processes"
        return entry.jobs.isEmpty ? processes : processes + (entry.jobs.count == 1 ? ", 1 service" : ", \(entry.jobs.count) services")
    }
}

/// The module's content: what runs, or what is kept out.
struct ProcessesView: View {
    let model: ProcessesModel

    var body: some View {
        switch model.tab {
        case .blocked: BlockedList(model: model)
        case .ended: EndedList(model: model)
        default: ProgramList(model: model)
        }
    }
}
