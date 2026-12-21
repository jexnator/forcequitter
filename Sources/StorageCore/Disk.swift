import Darwin
import Foundation

/// Sizes as the Finder writes them.
public enum Bytes {
    public static func text(_ bytes: Int64) -> String {
        let format = ByteCountFormatter()
        format.countStyle = .file
        format.allowedUnits = bytes >= 1_000_000_000 ? [.useGB] : bytes >= 1_000_000 ? [.useMB] : [.useKB]
        format.zeroPadsFractionDigits = false
        return format.string(fromByteCount: max(bytes, 0))
    }
}

/// Why a walk does not go into a folder.
public enum Pass: Sendable {
    /// It belongs to a cloud service, and the walk was told to stay out of those.
    case cloud
    /// What is in it lies in a cloud and was never brought to this Mac.
    case away
}

/// What the file system knows about how much room things take.
public enum Disk {
    /// One entry met on a walk through a folder.
    enum Step {
        /// A folder is entered.
        case enter(path: UnsafePointer<CChar>, level: Int)
        /// A folder is left again. `isShut` if macOS did not let the walk into it.
        case leave(level: Int, isShut: Bool, bytes: Int64)
        /// A file, a link or anything else that is not a folder.
        case file(path: UnsafePointer<CChar>, bytes: Int64, modified: Int)
        /// A folder the walk does not go into, with the room the folder itself takes.
        case pass(path: UnsafePointer<CChar>, level: Int, why: Pass, bytes: Int64)
    }

    /// Walks through everything below a folder: never following a link, never leaving the
    /// volume, and counting a file that has several names once. This is how `du` does it.
    /// Nothing is fetched from a cloud on the way: what is not on this Mac counts for the
    /// room it takes here, which is none.
    /// - Parameters:
    ///   - clouds: Folders of cloud services to stay out of, spelled as the walk meets them.
    ///   - visit: Returns false to end the walk.
    static func walk(_ root: URL, passing clouds: [String] = [], visit: (Step) -> Bool) {
        guard let path = strdup(root.path) else { return }
        defer { free(path) }
        // Listing a folder that lies in a cloud would make macOS download it. For as long as
        // the walk lasts, this thread asks for nothing of the kind.
        let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(before, IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT)) }
        var roots: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let stream = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(stream) }
        var seen = Set<UInt64>(), passed: UnsafeMutablePointer<FTSENT>?
        while let entry = fts_read(stream) {
            let level = Int(entry.pointee.fts_level)
            let stat = entry.pointee.fts_statp.pointee
            let isGoing: Bool
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                // The folder that was asked for is always looked into.
                let why: Pass? = level == 0 ? nil : stat.st_flags & UInt32(SF_DATALESS) != 0 ? .away
                    : !clouds.isEmpty && clouds.contains(String(cString: entry.pointee.fts_path)) ? .cloud : nil
                if let why {
                    fts_set(stream, entry, FTS_SKIP)
                    passed = entry
                    isGoing = visit(.pass(path: entry.pointee.fts_path, level: level, why: why, bytes: Int64(stat.st_blocks) * 512))
                } else {
                    isGoing = visit(.enter(path: entry.pointee.fts_path, level: level))
                }
            case FTS_DP:
                // A folder that was passed by is handed out once more, and has nothing to add.
                if entry == passed {
                    passed = nil
                    continue
                }
                isGoing = visit(.leave(level: level, isShut: false, bytes: Int64(stat.st_blocks) * 512))
            case FTS_DNR:
                isGoing = visit(.leave(level: level, isShut: true, bytes: 0))
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                // A file with several names takes its room once.
                if stat.st_nlink > 1, !seen.insert(UInt64(stat.st_ino)).inserted { continue }
                isGoing = visit(.file(path: entry.pointee.fts_path, bytes: Int64(stat.st_blocks) * 512, modified: stat.st_mtimespec.tv_sec))
            default:
                // Something that could not even be looked at: it counts for nothing.
                continue
            }
            if !isGoing { return }
        }
    }

    /// The room a file or everything below a folder takes on disk. Zero for what is not there.
    public static func size(of url: URL, isCancelled: () -> Bool = { false }) -> Int64 {
        var total: Int64 = 0, count = 0
        walk(url) { step in
            switch step {
            case .file(_, let bytes, _), .leave(_, _, let bytes), .pass(_, _, _, let bytes): total += bytes
            case .enter: break
            }
            count += 1
            return count % 4096 != 0 || !isCancelled()
        }
        return total
    }

    /// When anything below a folder was last written to, in seconds since 1970. Nil if nothing is there.
    public static func newest(in url: URL) -> Int? {
        var newest: Int?
        walk(url) { step in
            if case .file(_, _, let modified) = step { newest = max(newest ?? modified, modified) }
            return true
        }
        return newest
    }

    /// How large the volume a path is on is, and how much of it is free for the user's own things.
    public static func volume(of url: URL) -> (total: Int64, free: Int64)? {
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return (Int64(total), free)
    }
}
