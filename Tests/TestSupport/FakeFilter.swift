import ForcequitterKit
import Foundation

/// A packet filter that exists only here: its sets of rules, its main rules, who switched it on,
/// and a record of every command.
public final class FakeFilter: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [String] = []
    private var sets: [String: String] = [:]
    private var main = FakeFilter.base
    private var references: Set<String> = []
    private var handedOut = 0
    /// Commands that fail, by a word they contain.
    public var broken: Set<String> = []
    /// Rules another program loaded into the main rules while the filter runs.
    public var foreign: [String] = []

    public static let base = "scrub-anchor \"com.apple/*\"\nanchor \"com.apple/*\"\nload anchor \"com.apple\" from \"/etc/pf.anchors/com.apple\"\n"

    public init() {}

    public var log: [String] { lock.withLock { commands } }
    /// The main rules as they were loaded last.
    public var loaded: String { lock.withLock { main } }
    public var isEnabled: Bool { lock.withLock { !references.isEmpty } }
    public func rules(in anchor: PacketFilter.Anchor) -> String { lock.withLock { sets[anchor.name] ?? "" } }

    public var run: PacketFilter.Runner {
        { tool, arguments, input in
            self.lock.withLock {
                let line = ([URL(fileURLWithPath: tool).lastPathComponent] + arguments).joined(separator: " ")
                self.commands.append(line)
                if self.broken.contains(where: { line.contains($0) }) { return (1, "pfctl: Syntax error") }
                switch arguments.count {
                case 4 where arguments[0] == "-a" && arguments[2] == "-f": self.sets[arguments[1]] = input ?? ""
                case 4 where arguments[0] == "-a" && arguments[2] == "-F": self.sets[arguments[1]] = nil
                case 4 where arguments[0] == "-a" && arguments[2] == "-s": return (0, self.sets[arguments[1]] ?? "")
                case 2 where arguments == ["-f", "-"]: self.main = input ?? ""
                case 2 where arguments == ["-f", "/etc/pf.conf"]: self.main = Self.base
                case 2 where arguments == ["-s", "info"]: return (0, "Status: \(self.references.isEmpty ? "Disabled" : "Enabled") for 0 days 00:01:00\n")
                case 2 where arguments == ["-s", "rules"] || arguments == ["-s", "nat"]:
                    // The filter lists the hooks of its main rules, each followed by what it applies to.
                    let wanted = arguments[1] == "rules" ? ["anchor ", "scrub-anchor "] : ["nat-anchor ", "rdr-anchor "]
                    let hooks = self.main.split(separator: "\n").filter { line in wanted.contains { line.hasPrefix($0) } }.map { String($0) + " all" }
                    return (0, (["No ALTQ support in kernel", "ALTQ related functions disabled"] + hooks + (arguments[1] == "rules" ? self.foreign : [])).joined(separator: "\n") + "\n")
                case 1 where arguments == ["-E"]:
                    self.handedOut += 1
                    let reference = "\(1_524_094_820_713_441_000 + self.handedOut)"
                    self.references.insert(reference)
                    return (0, "No ALTQ support in kernel\npf enabled\nToken : \(reference)\n")
                case 2 where arguments[0] == "-X": self.references.remove(arguments[1])
                default: return (1, "unexpected: \(line)")
                }
                return (0, "")
            }
        }
    }
}
