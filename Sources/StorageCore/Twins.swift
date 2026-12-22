import CryptoKit
import Darwin
import Foundation
import os

/// Finds files that hold exactly the same.
enum Twins {
    /// Groups of files with the same content, those that waste most first. In each group the one
    /// to keep comes first: not the one that only passed through Downloads, and otherwise the oldest.
    ///
    /// Only files of the same length can be the same. Of those the beginning and the end are
    /// compared, and only where these match too, everything in between is read.
    static func find(among files: [Clutter.File], home: String, isCancelled: @escaping @Sendable () -> Bool = { false }) -> [[Clutter.File]] {
        let sameLength = Dictionary(grouping: files, by: \.length).values.filter { $0.count > 1 }.flatMap { $0 }
        let sameEnds = groups(of: sameLength, by: { ends(of: $0) }, isCancelled)
        let same = groups(of: sameEnds.flatMap { $0 }, by: { $0.length <= 2 * span ? ends(of: $0) : content(of: $0, isCancelled) }, isCancelled)
        guard !isCancelled() else { return [] }
        return same.compactMap { group -> [Clutter.File]? in
            // A copy the Finder made shares its data with the original: the two take the room of
            // one, and nothing is won without the second.
            var marks = Set<UInt64>()
            let copies = group.sorted { rank($0, home) < rank($1, home) }.filter { file in cloneMark(of: file.path).map { marks.insert($0).inserted } ?? true }
            return copies.count > 1 ? copies : nil
        }.sorted { (waste($1), $0[0].path) < (waste($0), $1[0].path) }
    }

    private static func waste(_ group: [Clutter.File]) -> Int64 { group.dropFirst().reduce(0) { $0 + $1.bytes } }

    private static func rank(_ file: Clutter.File, _ home: String) -> (Int, Int, Int, String) {
        let isPassing = ["Downloads", "Desktop"].contains { file.path.hasPrefix(home + "/" + $0 + "/") }
        return (isPassing ? 1 : 0, Disk.added(URL(fileURLWithPath: file.path)) ?? file.modified, file.path.count, file.path)
    }

    /// Puts files with the same mark together. A mark is worked out on several threads; a file
    /// without one, because it cannot be read, is like no other.
    private static func groups(of files: [Clutter.File], by mark: @escaping @Sendable (Clutter.File) -> SHA256Digest?, _ isCancelled: @escaping @Sendable () -> Bool) -> [[Clutter.File]] {
        let marks = OSAllocatedUnfairLock(initialState: [SHA256Digest?](repeating: nil, count: files.count))
        DispatchQueue.concurrentPerform(iterations: files.count) { index in
            guard !isCancelled() else { return }
            let mark = Disk.withoutFetching { mark(files[index]) }
            marks.withLock { $0[index] = mark }
        }
        struct Key: Hashable {
            let length: Int64
            let mark: SHA256Digest
        }
        var found: [Key: [Clutter.File]] = [:]
        for (file, mark) in zip(files, marks.withLock { $0 }) {
            if let mark { found[Key(length: file.length, mark: mark), default: []].append(file) }
        }
        return found.values.filter { $0.count > 1 }
    }

    /// How much of the beginning and of the end is read first.
    private static let span: Int64 = 64 * 1024

    private static func ends(of file: Clutter.File) -> SHA256Digest? {
        read(file) { handle, buffer, hash in
            let end = max(file.length - span, 0)
            for offset in end > 0 ? [0, end] : [0] {
                let count = pread(handle, buffer.baseAddress, Int(span), offset)
                guard count > 0 else { return false }
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
            }
            return true
        }
    }

    private static func content(of file: Clutter.File, _ isCancelled: () -> Bool) -> SHA256Digest? {
        read(file) { handle, buffer, hash in
            var offset: off_t = 0
            while offset < file.length {
                let count = pread(handle, buffer.baseAddress, buffer.count, offset)
                guard count > 0, !isCancelled() else { return false }
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
                offset += off_t(count)
            }
            return true
        }
    }

    private static func read(_ file: Clutter.File, _ body: (Int32, UnsafeMutableRawBufferPointer, inout SHA256) -> Bool) -> SHA256Digest? {
        let handle = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard handle >= 0 else { return nil }
        defer { close(handle) }
        // What is read once for a comparison is not worth the memory other apps keep files in.
        _ = fcntl(handle, F_NOCACHE, 1)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16_384)
        defer { buffer.deallocate() }
        var hash = SHA256()
        return body(handle, buffer, &hash) ? hash.finalize() : nil
    }

    /// The mark that files carry which share their data. Nil if the volume knows none.
    static func cloneMark(of path: String) -> UInt64? {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID)
        var answer = [UInt32](repeating: 0, count: 3)
        let size = answer.count * MemoryLayout<UInt32>.size
        guard getattrlist(path, &wanted, &answer, size, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0, answer[0] == UInt32(size) else { return nil }
        let mark = UInt64(answer[1]) | UInt64(answer[2]) << 32
        return mark == 0 ? nil : mark
    }
}
