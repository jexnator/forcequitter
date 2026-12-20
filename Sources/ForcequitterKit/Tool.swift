import Foundation

/// Runs one of the command line tools that ship with macOS.
public enum Tool {
    /// What the tool printed, or nil if it could not be started or reported a failure.
    public static func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

/// A value that is worked out on first use, from whichever thread comes first.
public final class Lazy<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let make: () -> Value
    private var made: Value?

    public init(_ make: @escaping () -> Value) {
        self.make = make
    }

    public var value: Value {
        lock.withLock {
            if let made { return made }
            let value = make()
            made = value
            return value
        }
    }
}
