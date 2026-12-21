import CryptoKit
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

/// A job that was unloaded together with the program it belongs to, and what it takes to load
/// it again: the file that describes it, exactly as it was.
public struct Unloaded: Codable, Hashable, Sendable {
    public let service: LaunchdService
    /// The file launchd had the job from. Nil for a job that was handed to launchd without one.
    public let file: String?
    /// What the file held, as a SHA-256: a file that was changed since is not loaded.
    public let digest: String?
    /// The executable the job runs, which tells a service from the interface of an app.
    public let program: String?

    public init(service: LaunchdService, file: String?, digest: String?, program: String?) {
        self.service = service
        self.file = file
        self.digest = digest
        self.program = program
    }
}

/// A job that was not loaded again, and what stood in the way.
public struct Refusal: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// The helper has no note of having unloaded it since the Mac started.
        case unknown
        /// The file that described it is no longer where it was.
        case gone
        /// The file was changed since the job was unloaded.
        case changed
        /// The file is not one launchd would be given: outside its folders, a link, or writable by others.
        case unsafe
        /// launchd did not take it, for instance because the job is switched off.
        case refused
        /// It belongs to the whole Mac, and root access is off.
        case privilege
        /// It belongs to the whole Mac, and the root helper did not answer.
        case unreachable
    }

    public let label: String
    public let reason: Reason

    public init(label: String, reason: Reason) {
        self.label = label
        self.reason = reason
    }

    /// The reason in a few words, to follow the name of the job.
    public var explanation: String {
        switch reason {
        case .unknown: "was not unloaded by Forcequitter since the Mac started"
        case .gone: "has lost its file"
        case .changed: "has a file that was changed since"
        case .unsafe: "has a file launchd must not be given"
        case .refused: "was refused by launchd"
        case .privilege: "needs root access"
        case .unreachable: "got no answer from the root helper"
        }
    }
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

    /// What it takes to load a job again, taken down before it is unloaded.
    /// - Parameter bundle: The program the job belongs to, which may carry the file itself.
    public static func note(_ service: LaunchdService, of bundle: String? = nil) -> Unloaded {
        let file = isManageable(service.label) ? propertyList(of: service, in: bundle) : nil
        let plist = file.flatMap { NSDictionary(contentsOfFile: $0) }
        let program = plist?["Program"] as? String ?? (plist?["ProgramArguments"] as? [String])?.first
        return Unloaded(service: service, file: file, digest: file.flatMap(digest(of:)), program: program)
    }

    /// Whether launchd has a job loaded, running or not.
    public static func isLoaded(_ service: LaunchdService) -> Bool {
        isManageable(service.label) && launchctl("print", service.specifier).status == 0
    }

    /// Loads a job again that was unloaded with its program, from the file it had then.
    /// - Parameters:
    ///   - home: The home folder of the user the job's domain belongs to.
    ///   - bundle: The program the job belongs to, which may carry the file itself.
    /// - Returns: Nil once the job is loaded, otherwise what stood in the way.
    public static func load(_ job: Unloaded, home: String = NSHomeDirectory(), bundle: String? = nil) -> Refusal.Reason? {
        if isLoaded(job.service) { return nil }
        if let reason = objection(to: job, home: home, bundle: bundle) { return reason }
        guard let file = job.file, launchctl("bootstrap", job.service.domain, file).status == 0 || isLoaded(job.service) else { return .refused }
        return nil
    }

    /// What speaks against handing a job's file to launchd: it has to be the file that was
    /// there when the job was unloaded, in a place launchd reads jobs from, and nobody's to
    /// change but its owner's.
    static func objection(to job: Unloaded, home: String, bundle: String?) -> Refusal.Reason? {
        guard isManageable(job.service.label), let file = job.file, let digest = job.digest else { return .gone }
        let isSystem = job.service.domain == systemDomain
        let shared = isSystem ? "/Library/LaunchDaemons/" : "/Library/LaunchAgents/"
        let folders = [shared] + (isSystem ? [] : [home + "/Library/LaunchAgents/"]) + (bundle.map { [$0 + "/"] } ?? [])
        guard file.hasSuffix(".plist"), !file.split(separator: "/", omittingEmptySubsequences: false).contains(".."), folders.contains(where: file.hasPrefix) else { return .unsafe }
        var status = stat()
        guard lstat(file, &status) == 0 else { return .gone }
        // A plain file, not a link to one, that only its owner may write. In the Mac's own
        // folders that owner has to be root, as launchd itself demands.
        guard status.st_mode & S_IFMT == S_IFREG, status.st_mode & (S_IWGRP | S_IWOTH) == 0, !file.hasPrefix(shared) || status.st_uid == 0 else { return .unsafe }
        guard Self.digest(of: file) == digest, NSDictionary(contentsOfFile: file)?["Label"] as? String == job.service.label else { return .changed }
        return nil
    }

    /// The SHA-256 of a file as hexadecimal digits. Nil for a file that cannot be read.
    static func digest(of file: String) -> String? {
        guard let data = FileManager.default.contents(atPath: file) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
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

    /// The file that describes a job: the one with its label in the folders launchd reads, or
    /// in the program's own bundle, where apps keep the jobs they register themselves.
    private static func propertyList(of service: LaunchdService, in bundle: String? = nil) -> String? {
        let isSystem = service.domain == systemDomain
        let directories = (isSystem ? ["/Library/LaunchDaemons"] : [NSHomeDirectory() + "/Library/LaunchAgents", "/Library/LaunchAgents"])
            + (bundle.map { [$0 + "/Contents/Library/" + (isSystem ? "LaunchDaemons" : "LaunchAgents")] } ?? [])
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
