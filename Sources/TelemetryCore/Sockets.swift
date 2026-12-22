import Darwin
import ForcequitterKit
import Foundation

/// A connection of a process, or a port it waits at, as far as macOS tells everybody about it.
struct Socket: Equatable, Sendable {
    let pid: pid_t
    /// Both ends, in the words of the tool: "tcp4 *:8080<->*:*".
    let name: String
    /// The port on this side.
    let port: UInt16
    let isListening: Bool
    /// Bound to this Mac only, not reachable from the network.
    let isLocal: Bool
    /// What went through it so far, in both directions.
    let bytes: UInt64

    /// Every TCP port somebody listens on, whoever that is.
    static func listening() -> [Socket] {
        report("-m", "tcp", "-J", "state").filter { $0.isListening && $0.port > 0 }
    }

    /// Every connection that goes beyond this Mac, with what went through it.
    static func connections() -> [Socket] {
        report("-t", "external", "-J", "bytes_in,bytes_out")
    }

    /// One look by `nettop`, the tool of macOS that may see the sockets of every user and takes
    /// a few milliseconds for it. `netstat` would know the same, but tells nothing to a program
    /// that does not ship with macOS.
    private static func report(_ arguments: String...) -> [Socket] {
        parse(Tool.run("/usr/bin/nettop", ["-L", "1", "-n", "-x"] + arguments) ?? "")
    }

    /// Reads the report: a line per process, and below it one for each of its sockets.
    ///
    ///     ,state,
    ///     node.4821,,
    ///     tcp4 127.0.0.1:3000<->*:*,Listen,
    ///
    /// The columns are found by the header. They are counted from the right, because the name of
    /// a process may contain whatever separates them.
    static func parse(_ report: String) -> [Socket] {
        let lines = report.split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false) }
        guard let header = lines.first, header.count > 1 else { return [] }
        func value(_ column: Substring, in line: [Substring]) -> Substring? {
            header.lastIndex(of: column).map { line[line.count - header.count + $0] }
        }
        var owner: pid_t?
        return lines.dropFirst().compactMap { line in
            guard line.count >= header.count else { return nil }
            let name = line.dropLast(header.count - 1).joined(separator: ",")
            guard let ends = name.range(of: "<->"), let space = name.firstIndex(of: " "), space < ends.lowerBound else {
                owner = name.split(separator: ".").last.flatMap { pid_t($0) }
                return nil
            }
            // An address of the old kind has a colon before its port, one of the new kind a full stop.
            let near = name[name.index(after: space)..<ends.lowerBound]
            guard let owner, let mark = near.lastIndex(where: { $0 == ":" || $0 == "." }) else { return nil }
            let address = near[..<mark], bytes = ["bytes_in", "bytes_out"].compactMap { value($0, in: line).flatMap { UInt64($0) } }
            return Socket(pid: owner, name: name, port: UInt16(near[mark...].dropFirst()) ?? 0, isListening: value("state", in: line) == "Listen",
                          isLocal: address.hasPrefix("127.") || address == "::1", bytes: bytes.reduce(0, +))
        }
    }
}
