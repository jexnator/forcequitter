import Darwin
import ForcequitterKit
import Foundation

/// A command somebody has started in a terminal and that has the terminal to itself right now: a
/// build, a download, a copy. A shell that waits for the next command is none.
public struct TerminalJob: Identifiable, Equatable, Sendable {
    public let id: pid_t
    /// What was typed, as far as it says what is going on: "npm run test", "backup.sh", "rsync".
    public let name: String
    public let started: Date

    public init(id: pid_t, name: String, started: Date) {
        self.id = id
        self.name = name
        self.started = started
    }

    /// The commands of this user that run in a terminal, the latest first.
    public static func running() -> [TerminalJob] {
        ProcessTable.table().compactMap { info in
            let pid = info.kp_proc.p_pid, session = info.kp_eproc
            // It has a terminal, it is in front there, and it leads what was started with it.
            guard session.e_tdev != -1, session.e_tpgid == session.e_pgid, pid == session.e_pgid, session.e_ucred.cr_uid == getuid(),
                  let path = Executable.path(of: pid), let name = name(path, words: words(of: pid)) else { return nil }
            return TerminalJob(id: pid, name: name, started: Date(timeIntervalSince1970: TimeInterval(info.kp_proc.p_un.__p_starttime.tv_sec)))
        }
        .sorted { ($0.started, $0.id) > ($1.started, $1.id) }
    }

    private static let shells: Set<String> = ["bash", "csh", "dash", "fish", "ksh", "nu", "pwsh", "sh", "tcsh", "zsh"]
    /// What only carries out what a script says. The script is what somebody would call it by.
    private static let interpreters = ["bun", "deno", "node", "perl", "php", "python", "ruby"]
    /// What only holds other commands, or lets somebody in.
    private static let holders: Set<String> = ["login", "screen", "tmux"]

    /// - Parameters:
    ///   - path: The executable, for a command that does not say what it was called by.
    ///   - words: The command line, beginning with the command itself.
    /// - Returns: Nil for what waits for somebody to type.
    static func name(_ path: String, words: [String]) -> String? {
        var words = words.filter { !$0.isEmpty }
        // A program that gives itself a title leaves nothing but that: "npm run build".
        if words.count == 1, words[0].contains(" ") { words = words[0].split(separator: " ").map(String.init) }
        // What it was called by says more than its file, which can be a version number behind a
        // link. A shell somebody logged in with has a dash in front.
        var tool = ((words.first ?? path) as NSString).lastPathComponent, rest = words.dropFirst()
        if tool.hasPrefix("-") { tool.removeFirst() }
        guard !tool.isEmpty, !holders.contains(tool) else { return nil }
        let isShell = shells.contains(tool)
        if isShell || interpreters.contains(where: { tool.lowercased().hasPrefix($0) }) {
            if let script = rest.first, !script.hasPrefix("-") {
                tool = (script as NSString).lastPathComponent
                rest = rest.dropFirst()
            } else if isShell ? !rest.contains("-c") : rest.isEmpty {
                return nil
            } else {
                return tool
            }
        }
        // "npm run test": plain words belong to the name. A path, an address or an option is what
        // it works with.
        let more = rest.prefix { word in word.count <= 16 && word.first?.isLetter == true && word.allSatisfy { $0.isLetter || $0.isNumber || "-_:".contains($0) } }
        return ([tool] + more.prefix(2)).joined(separator: " ")
    }

    /// The command line of a process of this user. What the kernel keeps right behind it, the
    /// environment, is not looked at.
    static func words(of pid: pid_t) -> [String] {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        return words(in: bytes.prefix(size))
    }

    /// First the number of words, then the path of the executable, zeros up to an even address,
    /// and then the words, each with a zero behind it.
    static func words(in bytes: ArraySlice<UInt8>) -> [String] {
        let head = MemoryLayout<Int32>.size
        guard bytes.count > head else { return [] }
        let count = bytes.prefix(head).reversed().reduce(0) { $0 << 8 | Int($1) }
        let words = bytes.dropFirst(head).drop { $0 != 0 }.drop { $0 == 0 }
        guard (1...4096).contains(count) else { return [] }
        return words.split(separator: 0, maxSplits: count, omittingEmptySubsequences: false).prefix(count).map { String(decoding: $0, as: UTF8.self) }
    }
}
