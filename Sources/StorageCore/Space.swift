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
    ///   - progress: Called now and then, from any thread.
    ///   - isCancelled: Asked now and then; true ends the look and returns nil.
    public static func look(at location: URL, passing clouds: [String] = [], progress: @escaping @Sendable (Headway) -> Void = { _ in },
                            isCancelled: @escaping @Sendable () -> Bool = { false }) -> SpaceMap? {
        Look.take(at: location, passing: clouds, isHome: false, progress: progress, isCancelled: isCancelled)?.map
    }
}

public extension SpaceScan {
    /// How a look from `location` spells a place, from there on. Nil if it lies elsewhere.
    static func path(of url: URL, seenFrom location: URL) -> String? {
        let path = url.path, top = location.path == "/" ? "" : location.path
        if path.hasPrefix(top + "/") { return String(path.dropFirst(top.count + 1)) }
        // The data volume holds what the user knows from the top of the disk on.
        return top == "/System/Volumes/Data" ? String(path.dropFirst()) : nil
    }

    /// Takes something out of a map after it left its place: every folder on the way to it gets
    /// lighter by what it took.
    /// - Parameters:
    ///   - path: Where it was, from the top of the map on.
    ///   - bytes: The room it took, in case it was too small to have a line of its own.
    /// - Returns: What was taken out, to be put somewhere else, or back.
    @discardableResult
    static func take(_ path: String, bytes: Int64, from root: Node) -> Node {
        let name = (path as NSString).lastPathComponent, (trail, missing) = trail(to: (path as NSString).deletingLastPathComponent, in: root)
        let node = (missing.isEmpty ? trail.last?.children.first { $0.name == name } : nil) ?? Node(name: name, isFolder: false, bytes: bytes)
        trail.last?.children.removeAll { $0 === node }
        weigh(trail, by: -node.bytes)
        return node
    }

    /// Puts something into a folder of a map, by the path of the folder from the top on.
    static func put(_ node: Node, into folder: String, of root: Node) {
        var (trail, missing) = trail(to: folder, in: root)
        if node.bytes >= (node.isFolder ? folderFloor : fileFloor) {
            // A folder that was too small for a line gets one with what it holds now.
            for name in missing {
                let next = Node(name: name, isFolder: true)
                trail.last?.children.append(next)
                trail.append(next)
            }
            trail.last?.children.append(node)
        }
        weigh(trail, by: node.bytes)
    }

    /// The folders on the way to a place as far as they have a line of their own, and the names of those that have none.
    private static func trail(to folder: String, in root: Node) -> (nodes: [Node], missing: [String]) {
        var nodes = [root], names = folder.split(separator: "/").map(String.init)[...]
        while let name = names.first, let next = nodes.last?.children.first(where: { $0.name == name }) {
            nodes.append(next)
            names.removeFirst()
        }
        return (nodes, Array(names))
    }

    private static func weigh(_ trail: [Node], by bytes: Int64) {
        for folder in trail { folder.bytes = max(folder.bytes + bytes, 0) }
        // Heavier or lighter, each may now stand elsewhere among its neighbours.
        for folder in trail { folder.children.sort { ($1.bytes, $0.name) < ($0.bytes, $1.name) } }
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
