import CoreServices
import Darwin
import Foundation
import os

/// Sizes the way one says them, counted like the Finder does and with no more digits than
/// anybody needs: "3.5 MB", "12.4 GB", "195 GB".
public enum Bytes {
    public static func text(_ bytes: Int64) -> String {
        let value = Double(max(bytes, 0)), units: [(size: Double, name: String)] = [(1e12, "TB"), (1e9, "GB"), (1e6, "MB")]
        // A unit begins where the one below it would be rounded up to a thousand.
        guard let unit = units.first(where: { value >= $0.size * 0.9995 }) else { return "\(Int((value / 1000).rounded())) KB" }
        let amount = value / unit.size, digits = unit.name == "TB" ? 2 : amount < (unit.name == "GB" ? 99.95 : 9.95) ? 1 : 0
        let text = String(format: "%.\(digits)f", amount)
        return (digits == 0 ? text : String(text.reversed().drop { $0 == "0" }.drop { $0 == "." }.reversed())) + " " + unit.name
    }
}

/// How long ago something was, the way one says it: "today", "3 weeks ago".
public enum Ago {
    /// - Parameters:
    ///   - time: Seconds since 1970, like `now`.
    public static func text(_ time: Int, now: Int, calendar: Calendar = .current) -> String {
        let then = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(time))), today = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(now)))
        let days = calendar.dateComponents([.day], from: then, to: today).day ?? 0
        switch days {
        case ..<1: return "today"
        case 1: return "yesterday"
        case ..<14: return "\(days) days ago"
        case ..<61: return "\(days / 7) weeks ago"
        case ..<730: return "\(days * 12 / 365) months ago"
        default: return "\(days / 365) years ago"
        }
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
        withoutFetching { walk(path, passing: clouds, visit: visit) }
    }

    /// Does some work on a thread that asks for nothing to be fetched meanwhile: listing a folder
    /// or reading a file that lies in a cloud would make macOS download it.
    static func withoutFetching<Result>(_ work: () -> Result) -> Result {
        let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(before, IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT)) }
        return work()
    }

    private static func walk(_ path: UnsafeMutablePointer<CChar>, passing clouds: [String], visit: (Step) -> Bool) {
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
        measure(url, isCancelled: isCancelled).bytes
    }

    /// The room something takes, and when anything in it was last written to, in seconds since
    /// 1970. Nil for the time if nothing is there.
    static func measure(_ url: URL, isCancelled: () -> Bool = { false }) -> (bytes: Int64, newest: Int?) {
        var bytes: Int64 = 0, newest: Int?, count = 0
        walk(url) { step in
            switch step {
            case .file(let path, let size, let modified):
                bytes += size
                if !isMark(path) { newest = max(newest ?? modified, modified) }
            case .leave(_, _, let size), .pass(_, _, _, let size): bytes += size
            case .enter: break
            }
            count += 1
            return count % 4096 != 0 || !isCancelled()
        }
        return (bytes, newest)
    }

    /// What macOS itself keeps in a folder, such as the way the Finder shows it. It is written to
    /// whether or not anybody uses the rest.
    private static func isMark(_ path: UnsafePointer<CChar>) -> Bool {
        guard let slash = strrchr(path, 0x2F) else { return false }
        return strncmp(slash, "/.com.apple.", 12) == 0 || strcmp(slash, "/.DS_Store") == 0
    }

    /// Measures many things at once, on several threads. What belongs together is added up.
    static func measure(_ things: [[URL]], isCancelled: @escaping @Sendable () -> Bool) -> [(bytes: Int64, newest: Int?)] {
        let sums = OSAllocatedUnfairLock(initialState: [(bytes: Int64, newest: Int?)](repeating: (0, nil), count: things.count))
        let parts = things.enumerated().flatMap { index, urls in urls.map { (index, $0) } }
        DispatchQueue.concurrentPerform(iterations: parts.count) { turn in
            guard !isCancelled() else { return }
            let (index, url) = parts[turn], found = measure(url, isCancelled: isCancelled)
            sums.withLock { sums in
                sums[index].bytes += found.bytes
                sums[index].newest = [sums[index].newest, found.newest].compactMap { $0 }.max()
            }
        }
        return sums.withLock { $0 }
    }

    /// When a file or an app was last opened, as Spotlight remembers it, in seconds since 1970.
    public static func lastOpened(_ url: URL) -> Int? {
        guard let item = MDItemCreate(nil, url.path as CFString), let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date else { return nil }
        return Int(date.timeIntervalSince1970)
    }

    /// When something came to the folder it lies in, in seconds since 1970.
    public static func added(_ url: URL) -> Int? {
        let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
        return (values?.addedToDirectoryDate ?? values?.creationDate).map { Int($0.timeIntervalSince1970) }
    }

    /// When an app was installed or last updated, in seconds since 1970. An update of macOS puts
    /// every app into its folder anew, which dates the bundle, but not what lies in it.
    public static func installed(_ app: URL) -> Int? {
        added(app.appending(path: "Contents")) ?? added(app)
    }

    /// The same place without a link on the way to it: what lists a folder spells it like that.
    public static func real(_ url: URL) -> URL {
        guard let path = realpath(url.path, nil) else { return url }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    /// How large the volume a path is on is, and how much of it is free for the user's own things.
    public static func volume(of url: URL) -> (total: Int64, free: Int64)? {
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return (Int64(total), free)
    }
}
