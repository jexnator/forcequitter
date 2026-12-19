import Foundation
import ForcequitterCore

// Helpers shared by the test targets.

/// A throwaway program on disk: a bundle around a tiny executable built for the test run.
/// System binaries cannot stand in for it, because macOS refuses to launch copies of them.
public struct Fixture {
    public let bundle: String
    public var executable: String { bundle + "/Contents/MacOS/fixture" }
    public var target: Target { Target(path: bundle) }
    /// Processes running out of the bundle, plus the children they started.
    public var running: [ProcessEntry] {
        let table = ProcessTable.snapshot()
        let own = table.filter { target.contains($0.path) }
        return own + table.filter { entry in own.contains { $0.pid == entry.parent } }
    }

    /// Modes: `idle` waits forever, `stubborn` also ignores polite signals, `parent` keeps a child process.
    private static let source = """
        #include <signal.h>
        #include <string.h>
        #include <unistd.h>
        int main(int argc, char **argv) {
            const char *mode = argc > 1 ? argv[1] : "idle";
            if (!strcmp(mode, "stubborn")) { signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN); signal(SIGHUP, SIG_IGN); }
            if (!strcmp(mode, "parent") && fork() == 0) { execl("/bin/sleep", "sleep", "300", (char *)0); _exit(1); }
            for (;;) pause();
        }
        """

    /// Compiled once per test run, then copied into every fixture bundle.
    private static let binary: Result<String, Error> = Result {
        let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-fixture-\(getpid())").path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try source.write(toFile: directory + "/fixture.c", atomically: true, encoding: .utf8)
        let compiler = try run("/usr/bin/cc", ["-O", "-o", directory + "/fixture", directory + "/fixture.c"])
        compiler.waitUntilExit()
        guard compiler.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return directory + "/fixture"
    }

    public init() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: directory + "/Fixture.app/Contents/MacOS", withIntermediateDirectories: true)
        // The kernel reports canonical paths, so the fixture has to speak in them as well.
        guard let canonical = realpath(directory, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(canonical) }
        bundle = String(cString: canonical) + "/Fixture.app"
        try FileManager.default.copyItem(atPath: Self.binary.get(), toPath: executable)
    }

    @discardableResult
    public func launch(_ mode: String = "idle") throws -> Process {
        try run(executable, [mode])
    }

    public func remove() {
        _ = Terminator.run(target, .kill)
        try? FileManager.default.removeItem(atPath: (bundle as NSString).deletingLastPathComponent)
    }
}

@discardableResult
public func run(_ executable: String, _ arguments: [String]) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
}

/// Polls until `condition` holds; returns false on timeout.
public func eventually(within seconds: Double = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        usleep(5_000)
    }
    return condition()
}

/// Collects values delivered from another queue.
public final class Recorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []

    public init() {}
    public var values: [Value] { lock.withLock { storage } }
    public func record(_ value: Value) { lock.withLock { storage.append(value) } }
}
