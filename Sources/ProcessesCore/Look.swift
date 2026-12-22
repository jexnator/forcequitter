import Darwin
import Foundation
import Hardware

/// One look at what runs on the Mac, and what each process has used so far.
public struct Look: Sendable {
    public let programs: [Program]
    /// As far as it may be read.
    public let usages: [pid_t: Usage]
    /// Seconds on a clock that never jumps.
    public let at: TimeInterval

    /// - Parameters:
    ///   - frontends: What the window server knows per process, for a caller that can ask it.
    ///   - own: Root of a program that is left out, such as the calling app.
    ///   - others: Reads what the processes of other users have used, in whatever way the caller
    ///     has. It is given the user whose processes were read already.
    public static func take(_ frontends: [pid_t: Frontend] = [:], excluding own: String? = nil,
                            others: (uid_t) -> [pid_t: Usage] = { _ in [:] }) -> Look {
        let table = ProcessTable.snapshot()
        let now = ProcessInfo.processInfo.systemUptime
        let user = getuid()
        let usages = Usage.read(table.lazy.filter { $0.uid == user }.map(\.pid)).merging(others(user)) { own, _ in own }
        return Look(programs: Program.group(table, frontends: frontends, excluding: own, patron: Responsibility.patron), usages: usages, at: now)
    }
}
