import Darwin
import Dispatch

/// Tells when a process has ended. The kernel says so by itself: nobody looks in between, and one
/// that is gone already is told of at once.
@MainActor
public final class Ending {
    private let source: any DispatchSourceProcess

    public init(of pid: pid_t, _ onEnd: @escaping @MainActor () -> Void) {
        source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { onEnd() } }
        source.resume()
    }

    public func cancel() {
        source.cancel()
    }
}
