import CoreAudio
import CoreGraphics
import Darwin
import Hardware
import ProcessesCore

/// Every process that works for an app: what it started, what runs out of its bundle, and what
/// macOS runs on its behalf, such as the processes that draw its web pages. Holding back only the
/// one that owns the windows would leave the rest running at full speed, and in a browser the rest
/// is where the work is.
public enum Family {
    /// The process a family starts with.
    public struct Head: Hashable, Sendable {
        public let pid: pid_t
        /// Root of its bundle, if it has one.
        public let bundle: String?

        public init(pid: pid_t, bundle: String?) {
            self.pid = pid
            self.bundle = bundle
        }
    }

    /// Sorts processes to the heads they work for, each to one at most. A head is a family of its
    /// own wherever it came from: an app that was started from a terminal is not the terminal's.
    /// - Parameter patron: Tells which process another one works for.
    /// - Returns: The members by head, the head included.
    public static func sort(_ entries: [ProcessEntry], to heads: [Head], patron: (pid_t) -> pid_t? = Responsibility.patron) -> [pid_t: [pid_t]] {
        let table = Dictionary(entries.map { ($0.pid, $0) }) { first, _ in first }
        // Where one bundle lies inside another, the inner one is the closer relative.
        let roots = heads.compactMap { head in head.bundle.map { (path: $0.hasSuffix("/") ? $0 : $0 + "/", pid: head.pid) } }.sorted { $0.path.count > $1.path.count }
        var owners: [pid_t: pid_t?] = Dictionary(heads.map { ($0.pid, $0.pid) }) { first, _ in first }

        func owner(of pid: pid_t) -> pid_t? {
            if let known = owners[pid] { return known }
            // Nobody yet, which also ends a walk in circles.
            owners.updateValue(nil, forKey: pid)
            guard let entry = table[pid] else { return nil }
            let found = (entry.parent > 1 ? owner(of: entry.parent) : nil)
                ?? roots.first { entry.path.hasPrefix($0.path) }?.pid
                ?? patron(pid).flatMap(owner)
            owners.updateValue(found, forKey: pid)
            return found
        }

        var families: [pid_t: [pid_t]] = [:]
        for entry in entries where entry.pid > 1 && entry.pid != getpid() {
            if let head = owner(of: entry.pid) { families[head, default: []].append(entry.pid) }
        }
        return families.mapValues { $0.sorted() }
    }
}

/// Which processes are playing or recording sound right now. Those are left alone: a call or
/// music that stutters is worse than whatever holding them back would win.
public enum Audible {
    /// Empty on a macOS that does not tell, which only means that nothing is spared.
    public static func pids() -> Set<pid_t> {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &objects) == noErr else { return [] }
        return Set(objects.compactMap { object in
            guard read(kAudioProcessPropertyIsRunning, of: object) != 0 else { return nil }
            let pid = read(kAudioProcessPropertyPID, of: object)
            return pid > 0 ? pid_t(pid) : nil
        })
    }

    private static func read(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> Int32 {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Int32 = 0, size = UInt32(MemoryLayout<Int32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : 0
    }
}

/// Which processes every key press or click passes through before it arrives, as with a tool that
/// changes what a key does. Those are left alone as well: held back, they would hold back the
/// keyboard of the whole Mac.
public enum Gatekeepers {
    public static func pids() -> Set<pid_t> {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return [] }
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &taps, &count) == .success else { return [] }
        // One that only listens is not waited for, and one that watches a single process is that
        // process's own affair.
        return Set(taps.prefix(Int(count)).filter { $0.enabled && $0.options == .defaultTap && $0.processBeingTapped == 0 }.map(\.tappingProcess))
    }
}
