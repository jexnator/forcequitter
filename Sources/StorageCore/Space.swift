import CoreGraphics
import Foundation

/// A folder or a large file, with the room it takes and what is in it.
public final class Node: Identifiable, @unchecked Sendable {
    public let name: String
    public let isFolder: Bool
    /// Everything below it, whether or not it is listed among the children.
    public internal(set) var bytes: Int64
    /// What is large enough to be worth a line: folders from a megabyte, files from sixteen.
    /// Largest first.
    public internal(set) var children: [Node] = []
    /// macOS did not let the look into it.
    public internal(set) var isShut = false
    /// Somewhere below it is a folder the look did not get into, or stayed out of.
    public internal(set) var holdsShut = false
    /// A cloud service's folder the look stayed out of: it is listed, what is in it is not counted.
    public let isCloud: Bool

    public init(name: String, isFolder: Bool, bytes: Int64 = 0, children: [Node] = [], isShut: Bool = false, isCloud: Bool = false) {
        self.name = name
        self.isFolder = isFolder
        self.bytes = bytes
        self.children = children
        self.isShut = isShut
        self.isCloud = isCloud
    }

    /// The room taken by what is too small for a line of its own.
    public var rest: Int64 {
        max(bytes - children.reduce(0) { $0 + $1.bytes }, 0)
    }
}

/// The result of a look at a folder.
public struct SpaceMap: Sendable {
    public let root: Node
    public let location: URL
    /// How many files and folders were looked at.
    public let entries: Int
    /// Folders macOS kept shut, by their path below the root.
    public let shut: [String]
    /// Folders of cloud services the look stayed out of, by their path below the root.
    public let clouds: [String]

    public init(root: Node, location: URL, entries: Int, shut: [String] = [], clouds: [String] = []) {
        self.root = root
        self.location = location
        self.entries = entries
        self.shut = shut
        self.clouds = clouds
    }
}

/// Finds out where the room on a disk went.
public enum SpaceScan {
    /// A folder gets a line of its own from this size on, a file from the second one.
    static let folderFloor: Int64 = 1_000_000
    static let fileFloor: Int64 = 16_000_000

    /// The folders cloud services keep their files in, spelled as a look from `location` meets
    /// them: on the data volume a home folder comes with the volume in front.
    public static func clouds(of home: URL, seenFrom location: URL) -> [String] {
        let home = home.path, root = location.path
        let base = home == root || home.hasPrefix(root.hasSuffix("/") ? root : root + "/") ? home : root + home
        return ["Library/CloudStorage", "Library/Mobile Documents"].map { base + "/" + $0 }
    }

    /// Looks at everything below a folder. Only what is large is kept: a home folder has a
    /// million files, and a list of them would take more memory than it is worth.
    /// - Parameters:
    ///   - clouds: Folders of cloud services to stay out of, as `clouds(of:seenFrom:)` spells them.
    ///   - progress: Called now and then with how many entries were seen and where the look is.
    ///   - isCancelled: Asked now and then; true ends the look and returns nil.
    public static func look(at location: URL, passing clouds: [String] = [], progress: (Int, String) -> Void = { _, _ in },
                            isCancelled: () -> Bool = { false }) -> SpaceMap? {
        var stack: [Node] = [], shut: [String] = [], passed: [String] = [], entries = 0, steps = 0, root: Node?, isOver = false
        Disk.walk(location, passing: clouds) { step in
            steps += 1
            if steps % 8192 == 0 {
                if isCancelled() {
                    isOver = true
                    return false
                }
                progress(entries, stack.count > 1 ? stack[1].name : "")
            }
            switch step {
            case .enter(let path, _):
                entries += 1
                let full = String(cString: path)
                stack.append(Node(name: stack.isEmpty ? location.lastPathComponent : (full as NSString).lastPathComponent, isFolder: true))
            case .file(let path, let bytes, _):
                entries += 1
                guard let folder = stack.last else {
                    // The place to look at is a single file.
                    root = Node(name: location.lastPathComponent, isFolder: false, bytes: bytes)
                    return true
                }
                folder.bytes += bytes
                if bytes >= fileFloor { folder.children.append(Node(name: (String(cString: path) as NSString).lastPathComponent, isFolder: false, bytes: bytes)) }
            case .pass(let path, _, let why, let bytes):
                entries += 1
                guard let folder = stack.last else { return true }
                folder.bytes += bytes
                // What a cloud never brought here takes no room and gets no line. A cloud
                // folder that was stayed out of gets one: it explains what the sum lacks.
                guard why == .cloud else { return true }
                let name = (String(cString: path) as NSString).lastPathComponent
                folder.children.append(Node(name: name, isFolder: true, bytes: bytes, isCloud: true))
                passed.append((stack.dropFirst().map(\.name) + [name]).joined(separator: "/"))
            case .leave(let level, let isShut, let bytes):
                guard let node = stack.popLast() else { return true }
                node.bytes += bytes
                node.isShut = isShut
                node.children.sort { $0.bytes > $1.bytes }
                node.holdsShut = node.children.contains { $0.isShut || $0.isCloud || $0.holdsShut }
                if isShut, level > 0, shut.count < 40 { shut.append((stack.dropFirst().map(\.name) + [node.name]).joined(separator: "/")) }
                guard let parent = stack.last else {
                    root = node
                    return true
                }
                parent.bytes += node.bytes
                // A folder macOS kept shut stays in the list whatever its size, and so does the
                // way to it: it is what explains a gap.
                if node.bytes >= folderFloor || isShut || node.holdsShut { parent.children.append(node) }
            }
            return true
        }
        guard !isOver, let root else { return nil }
        return SpaceMap(root: root, location: location, entries: entries, shut: shut, clouds: passed)
    }
}

public extension SpaceScan {
    /// Takes something out of a map after it left the disk: every folder on the way to it
    /// gets lighter by what it took.
    /// - Parameter trail: The folders from the top of the map down to the one that held it.
    static func drop(_ node: Node, from trail: [Node]) {
        guard let folder = trail.last, let index = folder.children.firstIndex(where: { $0 === node }) else { return }
        folder.children.remove(at: index)
        for (depth, ancestor) in trail.enumerated() {
            ancestor.bytes = max(ancestor.bytes - node.bytes, 0)
            // Lighter, it may now stand further down among its neighbours.
            if depth > 0 { trail[depth - 1].children.sort { $0.bytes > $1.bytes } }
        }
    }
}

/// Rectangles whose areas are in proportion to sizes, as close to squares as they can be.
public enum Treemap {
    /// - Parameter sizes: Largest first.
    /// - Returns: One rectangle per size, in the same order; an empty one for a size of nothing.
    public static func tiles(for sizes: [Double], in rect: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: sizes.count)
        let total = sizes.reduce(0) { $0 + max($1, 0) }
        guard total > 0, rect.width > 0, rect.height > 0 else { return result }
        let scale = Double(rect.width * rect.height) / total
        let places = sizes.indices.filter { sizes[$0] > 0 }, areas = places.map { sizes[$0] * scale }
        var free = rect, start = 0
        while start < areas.count {
            let side = Double(min(free.width, free.height))
            // How far from a square the worst tile of a row is, for a row of that many tiles.
            func worst(_ sum: Double, through end: Int) -> Double {
                let largest = areas[start..<end].max() ?? 0, smallest = areas[start..<end].min() ?? 0
                return max(side * side * largest / (sum * sum), sum * sum / (side * side * smallest))
            }
            var end = start + 1, sum = areas[start]
            // A row takes tiles for as long as that brings them closer to squares.
            while end < areas.count, worst(sum + areas[end], through: end + 1) <= worst(sum, through: end) {
                sum += areas[end]
                end += 1
            }
            let thickness = sum / side
            var offset = 0.0
            for index in start..<end {
                let length = areas[index] / thickness
                result[places[index]] = free.width >= free.height
                    ? CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length)
                    : CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness)
                offset += length
            }
            free = free.width >= free.height
                ? CGRect(x: free.minX + thickness, y: free.minY, width: max(free.width - thickness, 0), height: free.height)
                : CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: max(free.height - thickness, 0))
            start = end
        }
        return result
    }
}
