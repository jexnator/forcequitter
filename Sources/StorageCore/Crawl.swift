import Darwin
import Foundation
import os

/// What the file system says about one entry of a folder.
struct Entry {
    let name: String
    let isFolder: Bool
    /// The room it takes on the disk.
    let bytes: Int64
    /// How much a file holds, whether or not all of it lies on this Mac.
    let length: Int64
    let modified: Int
    /// How many names the file has.
    let links: UInt32
    let number: UInt64
    /// What is in it lies in a cloud and was never brought to this Mac.
    let isAway: Bool
}

/// Goes through everything below a folder on several threads at once, and asks the file system
/// for all a folder holds in one go. Entry by entry, a home folder of a million files takes the
/// better part of a minute; this way it takes seconds.
///
/// The same rules as in `Disk.walk`: no link is followed, the volume is not left, a file with
/// several names counts once, and nothing is fetched from a cloud.
final class Crawl<Folder: AnyObject>: @unchecked Sendable {
    /// A folder on its way through the crawl. `value` is what the caller keeps about it.
    final class Stop {
        let path: String
        let value: Folder
        let parent: Stop?
        /// Itself, and every folder in it that is not done yet.
        fileprivate var open = 1

        init(path: String, value: Folder, parent: Stop?) {
            self.path = path
            self.value = value
            self.parent = parent
        }
    }

    /// What the crawl does with what it meets. Everything about one folder comes from one
    /// thread at a time; different folders come from different threads.
    struct Visitor {
        /// All that lies in a folder. Returns the folders to go into, as they are to be kept.
        /// `isShut` if macOS did not let the crawl into it; there are no entries then.
        let read: (_ folder: Stop, _ entries: [Entry], _ bytes: Int64, _ isShut: Bool) -> [(name: String, value: Folder)]
        /// A folder is done, with everything below it. Its parent may be touched here.
        let close: (_ folder: Folder, _ parent: Folder?) -> Void
    }

    private let visitor: Visitor
    private let isCancelled: () -> Bool
    private let volume: dev_t
    /// Folders to look into, the newest first: that way a branch is finished before the next one
    /// is begun, and few of them are open at a time.
    private var waiting: [Stop]
    private var active = 0
    private var isOver = false
    private let turn = NSCondition()
    private let tree = NSLock()

    /// - Returns: Whether it got to the end.
    @discardableResult
    static func run(at root: URL, value: Folder, visitor: Visitor, isCancelled: @escaping () -> Bool = { false }) -> Bool {
        var status = stat()
        guard lstat(root.path, &status) == 0 else { return false }
        let crawl = Crawl(root: Stop(path: root.path == "/" ? "" : root.path, value: value, parent: nil), volume: status.st_dev, visitor: visitor, isCancelled: isCancelled)
        // Reading waits for the disk more than for the processor: more threads than fast cores
        // win little, and leave less to everybody else.
        DispatchQueue.concurrentPerform(iterations: min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 8)) { _ in crawl.work() }
        return !crawl.isOver
    }

    private init(root: Stop, volume: dev_t, visitor: Visitor, isCancelled: @escaping () -> Bool) {
        waiting = [root]
        self.volume = volume
        self.visitor = visitor
        self.isCancelled = isCancelled
    }

    private func work() {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 128 * 1024, alignment: 8)
        defer { buffer.deallocate() }
        Disk.withoutFetching {
            while let stop = next() {
                let folders = isCancelled() ? nil : look(into: stop, buffer)
                if let folders {
                    // Counted before anybody can take them on, and so before one can be done.
                    tree.withLock { stop.open += folders.count }
                }
                hand(folders)
                if folders != nil { close(stop) }
            }
        }
    }

    /// The next folder to look into. Waits while others may still find some; nil at the end.
    private func next() -> Stop? {
        turn.lock()
        defer { turn.unlock() }
        while true {
            if isOver { return nil }
            if let stop = waiting.popLast() {
                active += 1
                return stop
            }
            if active == 0 {
                turn.broadcast()
                return nil
            }
            turn.wait()
        }
    }

    /// Hands over what was found in a folder; nil calls the whole crawl off.
    private func hand(_ folders: [Stop]?) {
        turn.lock()
        defer { turn.unlock() }
        active -= 1
        if let folders { waiting += folders } else { isOver = true }
        if folders?.count == 1, active > 0 { turn.signal() } else { turn.broadcast() }
    }

    private func look(into stop: Stop, _ buffer: UnsafeMutableRawBufferPointer) -> [Stop] {
        let file = open(stop.path.isEmpty ? "/" : stop.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else {
            // Shut is what macOS keeps shut. What is gone by now is only gone.
            _ = visitor.read(stop, [], 0, errno == EPERM || errno == EACCES)
            return []
        }
        defer { Darwin.close(file) }
        var status = stat()
        guard fstat(file, &status) == 0 else { return [] }
        let own = Int64(status.st_blocks) * 512
        // Another volume begins here: it is not part of this one.
        guard status.st_dev == volume else {
            _ = visitor.read(stop, [], own, false)
            return []
        }
        var entries: [Entry] = []
        let isRead = Self.entries(of: file, buffer) { entries.append($0) }
        return visitor.read(stop, entries, own, !isRead && entries.isEmpty).map { Stop(path: stop.path + "/" + $0.name, value: $0.value, parent: stop) }
    }

    /// Whoever is the last to leave a folder closes it, and the one above it if that was the last there.
    private func close(_ stop: Stop) {
        var stop = stop
        while tree.withLock({
            stop.open -= 1
            return stop.open == 0
        }) {
            tree.withLock { visitor.close(stop.value, stop.parent?.value) }
            guard let parent = stop.parent else { return }
            stop = parent
        }
    }

    /// Hands out all a folder holds. False if macOS does not let it be read.
    private static func entries(of folder: Int32, _ buffer: UnsafeMutableRawBufferPointer, _ body: (Entry) -> Void) -> Bool {
        guard let base = buffer.baseAddress else { return false }
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = Bits.returned | Bits.error | Bits.name | Bits.type | Bits.modified | Bits.flags | Bits.number
        wanted.dirattr = Bits.folderBytes
        wanted.fileattr = Bits.links | Bits.bytes | Bits.length
        while true {
            let count = getattrlistbulk(folder, &wanted, base, buffer.count, 0)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return count == 0 }
            var next = UnsafeRawPointer(base)
            for _ in 0..<count {
                var field = Field(next)
                let size: UInt32 = field.take()
                let given: attribute_set_t = field.take()
                next += Int(size)
                // The answer holds what it could find out, in this order and with nothing for the rest.
                let failure: UInt32 = given.commonattr & Bits.error != 0 ? field.take() : 0
                guard failure == 0, given.commonattr & Bits.name != 0 else { continue }
                let place = field.at
                let name: attrreference_t = field.take()
                let type: UInt32 = given.commonattr & Bits.type != 0 ? field.take() : 0
                let modified: timespec = given.commonattr & Bits.modified != 0 ? field.take() : timespec()
                let flags: UInt32 = given.commonattr & Bits.flags != 0 ? field.take() : 0
                let number: UInt64 = given.commonattr & Bits.number != 0 ? field.take() : 0
                let folderBytes: Int64 = given.dirattr & Bits.folderBytes != 0 ? field.take() : 0
                let links: UInt32 = given.fileattr & Bits.links != 0 ? field.take() : 1
                let bytes: Int64 = given.fileattr & Bits.bytes != 0 ? field.take() : folderBytes
                let length: Int64 = given.fileattr & Bits.length != 0 ? field.take() : 0
                body(Entry(name: String(cString: (place + Int(name.attr_dataoffset)).assumingMemoryBound(to: CChar.self)), isFolder: type == VDIR.rawValue,
                           bytes: bytes, length: length, modified: modified.tv_sec, links: links, number: number, isAway: flags & UInt32(SF_DATALESS) != 0))
            }
        }
    }

    /// Reads one value after the other out of an answer, which packs them on four bytes.
    private struct Field {
        var at: UnsafeRawPointer

        init(_ at: UnsafeRawPointer) { self.at = at }

        mutating func take<Value: BitwiseCopyable>() -> Value {
            defer { at += (MemoryLayout<Value>.size + 3) & ~3 }
            return at.loadUnaligned(as: Value.self)
        }
    }
}

/// The attributes that are asked for, as the bits `getattrlist` knows them by.
private enum Bits {
    static let returned = attrgroup_t(ATTR_CMN_RETURNED_ATTRS), error = attrgroup_t(ATTR_CMN_ERROR), name = attrgroup_t(ATTR_CMN_NAME)
    static let type = attrgroup_t(ATTR_CMN_OBJTYPE), modified = attrgroup_t(ATTR_CMN_MODTIME), flags = attrgroup_t(ATTR_CMN_FLAGS), number = attrgroup_t(ATTR_CMN_FILEID)
    static let folderBytes = attrgroup_t(ATTR_DIR_ALLOCSIZE)
    static let links = attrgroup_t(ATTR_FILE_LINKCOUNT), bytes = attrgroup_t(ATTR_FILE_ALLOCSIZE), length = attrgroup_t(ATTR_FILE_DATALENGTH)
}
