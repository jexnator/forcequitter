import Foundation

/// A job in one of launchd's domains, e.g. `gui/501` + `com.vendor.agent`.
public struct LaunchdService: Codable, Hashable, Sendable {
    public let domain: String
    public let label: String

    public init(domain: String, label: String) {
        self.domain = domain
        self.label = label
    }

    var specifier: String { "\(domain)/\(label)" }
}

/// Thin wrapper around launchctl(1), the only supported interface to launchd.
/// Kept in one place so a change in launchctl stays a one-file fix.
public enum Launchd {
    public static let systemDomain = "system"

    /// The domain this process may manage: `system` as root, the caller's login session otherwise.
    public static var domain: String { getuid() == 0 ? systemDomain : "gui/\(getuid())" }

    /// Running jobs of the caller's domain by pid. This mapping comes from launchd itself,
    /// so a process cannot talk us into unloading a job it does not belong to.
    public static func running() -> [pid_t: LaunchdService] {
        let domain = self.domain
        var services: [pid_t: LaunchdService] = [:]
        // Output: "PID\tStatus\tLabel", with "-" as PID for jobs that are loaded but not running.
        for line in launchctl("list").output.split(separator: "\n").dropFirst() {
            let fields = line.split(separator: "\t", maxSplits: 2)
            guard fields.count == 3, let pid = pid_t(fields[0]), isManageable(fields[2]) else { continue }
            services[pid] = LaunchdService(domain: domain, label: String(fields[2]))
        }
        return services
    }

    /// Unloads a job for this boot or login session, which also stops KeepAlive from restarting it.
    /// Returns immediately; launchd only asks the process to exit, so the caller still has to kill it.
    public static func unload(_ service: LaunchdService) {
        guard isManageable(service.label) else { return }
        launchctl("bootout", service.specifier)
    }

    /// Keeps a job from being loaded again, across reboots, until `restore` is called.
    public static func disable(_ service: LaunchdService) {
        guard isManageable(service.label) else { return }
        launchctl("disable", service.specifier)
    }

    /// Undoes `disable` and loads the job again if its property list is in one of the standard places.
    public static func restore(_ service: LaunchdService) {
        guard isManageable(service.label) else { return }
        launchctl("enable", service.specifier)
        if let plist = propertyList(of: service) { launchctl("bootstrap", service.domain, plist) }
    }

    /// Guards the specifier we hand to launchctl: an empty label or one with a slash would address
    /// the whole domain, and booting that out ends the login session. `application.*` labels are
    /// per-launch instances created by LaunchServices and need no unloading.
    static func isManageable(_ label: some StringProtocol) -> Bool {
        !label.isEmpty && !label.hasPrefix("application.")
            && label.unicodeScalars.allSatisfy { $0 != "/" && $0.value > 0x20 && $0.value != 0x7F }
    }

    private static func propertyList(of service: LaunchdService) -> String? {
        let directories = service.domain == systemDomain
            ? ["/Library/LaunchDaemons"]
            : [NSHomeDirectory() + "/Library/LaunchAgents", "/Library/LaunchAgents"]
        for directory in directories {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            for file in files where file.hasSuffix(".plist") {
                let path = directory + "/" + file
                if NSDictionary(contentsOfFile: path)?["Label"] as? String == service.label { return path }
            }
        }
        return nil
    }

    @discardableResult
    private static func launchctl(_ arguments: String...) -> (status: Int32, output: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        // Drain before waiting: a full pipe would block launchctl forever.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
