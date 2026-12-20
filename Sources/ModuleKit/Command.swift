import Foundation

/// One entry of the command palette.
public struct Command: Identifiable {
    public enum Icon: Equatable, Sendable {
        case symbol(String)
        /// The Finder icon of a file or bundle.
        case file(String)
    }

    public let id: String
    public let title: String
    public let detail: String?
    public let icon: Icon
    /// Brings its module on screen before it runs, for commands that lead somewhere.
    public let opensModule: Bool
    /// The command was made for this very query (a result, a value read out of it), so it is
    /// listed first whether or not its title contains what was typed.
    public let isAnswer: Bool
    public let run: @MainActor () -> Void

    public init(id: String, title: String, detail: String? = nil, icon: Icon, opensModule: Bool = false, isAnswer: Bool = false,
                run: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.detail = detail
        self.icon = icon
        self.opensModule = opensModule
        self.isAnswer = isAnswer
        self.run = run
    }

    /// How well the title answers a query: nil for no match, higher is better.
    /// Deliberately simple and predictable: start of the title, start of a word, anywhere.
    func rank(for query: String) -> Int? {
        if isAnswer { return 4 }
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return 0 }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        guard let hit = title.range(of: needle, options: options) else { return nil }
        if hit.lowerBound == title.startIndex { return 3 }
        return title[..<hit.lowerBound].last?.isLetter == false ? 2 : 1
    }

    /// The commands that answer a query, best first. Equal ranks keep the order they came in.
    public static func ranked(_ commands: [Command], for query: String) -> [Command] {
        commands.enumerated()
            .compactMap { index, command in command.rank(for: query).map { (command, $0, index) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
            .map(\.0)
    }
}
