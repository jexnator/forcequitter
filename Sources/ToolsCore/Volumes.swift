import Darwin
import Foundation

/// A mounted volume that can be taken away: an external disk, a card, a disk image, a network share.
public struct Volume: Identifiable, Equatable, Sendable {
    public let url: URL
    public let name: String
    /// It lies on another computer and is reached over the network.
    public let isShare: Bool

    public var id: URL { url }

    public init(url: URL, name: String, isShare: Bool = false) {
        self.url = url
        self.name = name
        self.isShare = isShare
    }

    /// What is mounted right now and is not part of the Mac itself. The disk it runs from stays, and
    /// so does the one the user's folder is on, also where that is an external one.
    public static func removable() -> [Volume] {
        let keys: [URLResourceKey] = [.volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey, .volumeIsRootFileSystemKey, .volumeLocalizedNameKey]
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return mounted.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsRootFileSystem != true, !home.hasPrefix(url.path + "/"),
                  isRemovable(internal: values.volumeIsInternal, ejectable: values.volumeIsEjectable, removable: values.volumeIsRemovable, local: values.volumeIsLocal)
            else { return nil }
            return Volume(url: url, name: values.volumeLocalizedName ?? url.lastPathComponent, isShare: values.volumeIsLocal == false)
        }
    }

    /// Everything macOS itself would offer to eject goes, and so does what is mounted over the
    /// network.
    static func isRemovable(internal isInternal: Bool?, ejectable: Bool?, removable: Bool?, local: Bool?) -> Bool {
        if local == false { return true }
        return ejectable == true || removable == true || isInternal == false
    }

    /// Lets go of it, with everything else on the same disk. False if something still uses it.
    /// It never goes by force: what an app is about to write would be lost.
    public func eject() async -> Bool {
        await withCheckedContinuation { continuation in
            FileManager.default.unmountVolume(at: url, options: [.allPartitionsAndEjectDisk, .withoutUI]) { continuation.resume(returning: $0 == nil) }
        }
    }

    /// Lets go of several at once: one that takes its time holds nobody up. What counts afterwards
    /// is what is still there. One disk can hold several of them and takes them all along.
    public static func eject(_ volumes: [Volume], by eject: @escaping @Sendable (Volume) async -> Bool) async {
        await withTaskGroup(of: Void.self) { group in
            for volume in volumes { group.addTask { _ = await eject(volume) } }
        }
    }

    /// The processes that have a file open on it or stand in a folder of it, which is what keeps
    /// it from being ejected. Of other users only what macOS tells everybody.
    public func users() -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let size = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, url.path, UInt32(PROC_LISTPIDSPATH_PATH_IS_VOLUME), &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return pids.prefix(max(Int(size), 0) / MemoryLayout<pid_t>.stride).filter { $0 > 0 }
    }
}
