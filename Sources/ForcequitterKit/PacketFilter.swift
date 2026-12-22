import Foundation

/// The packet filter that is part of macOS, as far as Forcequitter uses it: a named set of rules
/// of its own, hooked in next to the rules macOS keeps itself. Runs inside the helper, as root.
///
/// Nothing is written to a file the system reads at boot, so a restart is always a way out. Each
/// set switches the filter on with a reference of its own and gives that reference back when it
/// goes, which is how macOS knows that the filter is still wanted by somebody else.
public struct PacketFilter: Sendable {
    /// The sets Forcequitter may hook in, in the order the filter asks them. The lockdown comes
    /// first: nothing a later set lets through gets past it.
    public enum Anchor: String, CaseIterable, Sendable {
        case lockdown, radar

        public var name: String { Identity.app + "." + rawValue }
    }

    /// Runs a tool with something to read and returns its exit status and everything it printed.
    public typealias Runner = @Sendable (_ tool: String, _ arguments: [String], _ input: String?) -> (status: Int32, output: String)

    private static let pfctl = "/sbin/pfctl"

    public let anchor: Anchor
    private let run: Runner
    private let base: @Sendable () -> String
    private let token: URL
    private let yields: Bool

    /// - Parameters:
    ///   - yieldsToOthers: Leaves the filter alone while another program has rules of its own
    ///     in it. Hooking a set in means loading the main rules anew, and that would wipe what
    ///     a VPN or a firewall put there while it runs. A convenience gives way to that; a
    ///     lockdown does not.
    ///   - base: The rules macOS loads at boot, to which the sets are added.
    ///   - directory: Where the reference to the enabled filter is kept until the set goes.
    public init(_ anchor: Anchor, yieldsToOthers: Bool = false, run: @escaping Runner = PacketFilter.system,
                base: @escaping @Sendable () -> String = { (try? String(contentsOfFile: "/etc/pf.conf", encoding: .utf8)) ?? "" },
                directory: URL = URL(fileURLWithPath: "/var/run")) {
        self.anchor = anchor
        yields = yieldsToOthers
        self.run = run
        self.base = base
        token = directory.appending(path: "\(Identity.helper).pf-token" + (anchor == .lockdown ? "" : "-" + anchor.rawValue))
    }

    /// The rules of this set as the filter has them. Empty if it has none.
    public var rules: String {
        let result = run(Self.pfctl, ["-a", anchor.name, "-s", "rules"], nil)
        return result.status == 0 ? result.output : ""
    }

    public var isRunning: Bool {
        run(Self.pfctl, ["-s", "info"], nil).output.contains("Status: Enabled")
    }

    /// Whether the filter really asks this set: it runs, and its main rules lead here. Another
    /// program that loads the main rules anew throws the way out, and the set then keeps its
    /// rules without anybody asking them.
    public var isInForce: Bool {
        let main = run(Self.pfctl, ["-s", "rules"], nil)
        let isHooked = main.status == 0 && main.output.split(separator: "\n").contains { $0.hasPrefix("anchor \"\(anchor.name)\"") }
        return isHooked && isRunning
    }

    /// Puts rules into this set, hooks the set in and makes sure the filter runs. Each step is
    /// undone if a later one fails: never half of it. Loading again replaces what was there.
    public func load(_ rules: String) -> Bool {
        guard !(yields && hasForeignRules) else { return false }
        guard run(Self.pfctl, ["-a", anchor.name, "-f", "-"], rules).status == 0, hook() else {
            clear()
            return false
        }
        // One reference per set, however often its rules are replaced.
        if reference == nil {
            let enabled = run(Self.pfctl, ["-E"], nil)
            if let reference = Self.token(in: enabled.output) { try? reference.write(to: token, atomically: true, encoding: .utf8) }
        }
        guard isInForce else {
            clear()
            return false
        }
        return true
    }

    /// Empties this set and unhooks it. The filter is only switched off again if it was this set
    /// that switched it on and no other set still wants it.
    public func clear() {
        // Nothing of this set is there: the filter is not touched at all.
        guard reference != nil || !rules.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = run(Self.pfctl, ["-a", anchor.name, "-F", "all"], nil)
        // Rules another program loaded in the meantime are theirs: the main rules stay as they are.
        if !(yields && hasForeignRules) { _ = hook() }
        if let reference { _ = run(Self.pfctl, ["-X", reference], nil) }
        try? FileManager.default.removeItem(at: token)
    }

    /// Whether another program has loaded rules of its own into the filter while it runs: the
    /// filter lists main rules that neither the system's file nor Forcequitter explains.
    public var hasForeignRules: Bool {
        let file = base()
        // A file somebody wrote rules into is theirs to keep in step; there is nothing to compare with.
        guard !Self.hasRulesOfItsOwn(file) else { return false }
        let ours = Anchor.allCases.map { "\"\($0.name)\"" }
        for kind in ["rules", "nat"] {
            let listed = run(Self.pfctl, ["-s", kind], nil)
            guard listed.status == 0 else { continue }
            for line in listed.output.split(separator: "\n") {
                let words = line.split(separator: " ")
                // What pfctl says about itself on the side is no rule.
                guard let first = words.first, !line.contains("ALTQ") else { continue }
                if first.hasSuffix("anchor"), words.count > 1, file.contains(words[1]) || ours.contains(String(words[1])) { continue }
                return true
            }
        }
        return false
    }

    /// Whether rules of the system hold more than the hooks macOS ships with.
    static func hasRulesOfItsOwn(_ file: String) -> Bool {
        file.split(separator: "\n").contains { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            return !text.isEmpty && !text.hasPrefix("#") && !["scrub-anchor ", "nat-anchor ", "rdr-anchor ", "dummynet-anchor ", "anchor ", "load anchor "].contains { text.hasPrefix($0) }
        }
    }

    private var reference: String? {
        guard let text = try? String(contentsOf: token, encoding: .utf8), !text.isEmpty, text.allSatisfy(\.isNumber) else { return nil }
        return text
    }

    /// Loads the main rules: exactly what macOS loads at boot, plus a hook for every set of ours
    /// that holds rules right now.
    private func hook() -> Bool {
        let live = Anchor.allCases.filter { set in
            let result = run(Self.pfctl, ["-a", set.name, "-s", "rules"], nil)
            return result.status == 0 && !result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !live.isEmpty else { return run(Self.pfctl, ["-f", "/etc/pf.conf"], nil).status == 0 }
        return run(Self.pfctl, ["-f", "-"], Self.hooked(base(), with: live)).status == 0
    }

    /// The system's rules with our sets hooked in after the system's own filter rules, in the
    /// order of `Anchor`.
    public static func hooked(_ base: String, with anchors: [Anchor]) -> String {
        let ours = Set(Anchor.allCases.map { "anchor \"\($0.name)\"" })
        var lines = base.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !ours.contains($0) }
        while lines.last?.isEmpty == true { lines.removeLast() }
        // Filter rules have their place: after the last of them, before anything is loaded.
        let place = lines.lastIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("anchor ") }.map { $0 + 1 } ?? lines.count
        lines.insert(contentsOf: Anchor.allCases.filter(anchors.contains).map { "anchor \"\($0.name)\"" }, at: place)
        return lines.joined(separator: "\n") + "\n"
    }

    /// The reference macOS hands out when the filter is switched on: "Token : 1234567890".
    public static func token(in output: String) -> String? {
        output.split(separator: "\n").lazy.compactMap { line -> String? in
            let fields = line.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            return fields.count == 2 && fields[0] == "Token" && !fields[1].isEmpty && fields[1].allSatisfy(\.isNumber) ? fields[1] : nil
        }.first
    }

    /// The real tools.
    public static let system: Runner = { tool, arguments, input in
        let process = Process(), output = Pipe(), source = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        process.standardInput = input == nil ? FileHandle.nullDevice : source
        do { try process.run() } catch { return (-1, "") }
        if let input {
            source.fileHandleForWriting.write(Data(input.utf8))
            try? source.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
