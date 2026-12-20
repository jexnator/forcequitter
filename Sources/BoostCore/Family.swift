import CoreAudio
import Darwin
import ProcessesCore

/// Every process that belongs to an app: what runs out of its bundle, and whatever those started.
/// Holding back only the process that owns the windows would leave its helpers running at full
/// speed, and in a browser the helpers are where the work is.
public enum Family {
    /// - Parameters:
    ///   - pid: The app's own process.
    ///   - bundle: Root of its bundle, if it has one.
    public static func pids(of pid: pid_t, bundle: String?, in entries: [ProcessEntry]) -> [pid_t] {
        let prefix = bundle.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        var members = Set(entries.filter { entry in entry.pid == pid || prefix.map { entry.path.hasPrefix($0) } == true }.map(\.pid))
        let children = Dictionary(grouping: entries, by: \.parent)
        var queue = Array(members)
        while let next = queue.popLast() {
            for child in children[next] ?? [] where members.insert(child.pid).inserted { queue.append(child.pid) }
        }
        return members.filter { $0 > 1 && $0 != getpid() }.sorted()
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
