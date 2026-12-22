import Darwin

/// Which process another one works for. macOS keeps note of it, so that a question about privacy
/// names the app and not its helper, and tells through a function it does not declare. Without
/// that function every process stands for itself.
public enum Responsibility {
    private static let ask = Dynamic.function("responsibility_get_pid_responsible_for_pid", in: "/usr/lib/libSystem.B.dylib",
                                              as: (@convention(c) (pid_t) -> pid_t).self)

    /// The process `pid` works for, if that is another one.
    public static func patron(of pid: pid_t) -> pid_t? {
        ask.map { $0(pid) }.flatMap { $0 > 0 && $0 != pid ? $0 : nil }
    }
}
