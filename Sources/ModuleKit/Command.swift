import Foundation

/// One entry of the command palette.
public struct Command: Identifiable {
    public enum Icon: Equatable, Sendable {
        case symbol(String)
        /// The Finder icon of a file or bundle.
        case file(String)
        /// A display in small with a part of it filled in, in shares of its width and height:
        /// where a window goes.
        case share(CGRect)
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

    /// How well a title answers a query, both of them plain: nil for no match, higher is better.
    /// Deliberately simple and predictable: start of the title, start of a word, beginnings or
    /// initials of its words, anywhere.
    private static func rank(_ title: String, for needle: String) -> Int? {
        if title.hasPrefix(needle) { return 4 }
        let words = title.unicodeScalars.split { !CharacterSet.alphanumerics.contains($0) }.map(Substring.init)
        if words.contains(where: { title[$0.startIndex...].hasPrefix(needle) }) { return 3 }
        // "sys set" and "ss" both mean System Settings.
        let typed = needle.split(separator: " ")
        if typed.count > 1, typed.allSatisfy({ part in words.contains { $0.hasPrefix(part) } }) { return 2 }
        if needle.count > 1, String(words.compactMap(\.first)).hasPrefix(needle) { return 2 }
        return title.contains(needle) ? 1 : nil
    }

    /// Without regard to case and accents.
    private static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The commands that answer a query, best first. Among equally good matches the ones used
    /// more often come first, and after that the order they came in.
    /// - Parameter uses: How often each command was run, by its identifier.
    public static func ranked(_ commands: [Command], for query: String, uses: [String: Int] = [:]) -> [Command] {
        let needle = plain(query.trimmingCharacters(in: .whitespaces))
        return commands.enumerated()
            .compactMap { index, command in
                (command.isAnswer ? 5 : needle.isEmpty ? 0 : rank(plain(command.title), for: needle))
                    .map { (command: command, rank: $0, uses: uses[command.id] ?? 0, index: index) }
            }
            .sorted { ($1.rank, $1.uses, $0.index) < ($0.rank, $0.uses, $1.index) }
            .map(\.command)
    }
}
