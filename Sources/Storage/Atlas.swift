import Foundation
import ModuleKit
import Observation
import ProcessesCore
import StorageCore

/// The state behind the Space page: where the room on the disk went, folder by folder.
@MainActor
@Observable
final class Atlas {
    private(set) var map: SpaceMap?
    /// The way from the folder that was looked at to the one that is shown.
    private(set) var trail: [Node] = [] {
        didSet { picked = nil }
    }
    /// The line the arrow keys are on, in the folder that is shown.
    private(set) var picked: Int?
    private(set) var isLooking = false
    private(set) var progress: Headway?

    @ObservationIgnored private let ground: Ground
    @ObservationIgnored private let bin: Bin
    @ObservationIgnored private var look: (flag: Flag, hold: Hold)?
    /// What left the map, to go back to its place if it is put back.
    @ObservationIgnored private var gone: [URL: Node] = [:]

    init(ground: Ground, bin: Bin) {
        self.ground = ground
        self.bin = bin
    }

    /// The folder that is shown.
    var shown: Node? { trail.last }

    /// What was looked at. A folder counts by its path: with or without a stroke at its end, its URL is another one.
    private var isHome: Bool { map?.location.path == ground.world.home.path }
    private var isDisk: Bool { map?.location.path == ground.world.disk.path }

    /// Where the folder that is shown, or something in it, lies on disk.
    func location(of node: Node? = nil) -> URL? {
        guard let map else { return nil }
        // The data volume shows what everybody knows from the top of the disk on.
        let top = isDisk ? URL(fileURLWithPath: "/") : map.location
        let folder = trail.dropFirst().reduce(top) { $0.appending(path: $1.name) }
        return node.map { folder.appending(path: $0.name) } ?? folder
    }

    // MARK: Look

    func look(at location: URL) {
        guard !isLooking, ground.canLook() else { return }
        let flag = Flag(), world = ground.world, clouds = ground.settings.countsClouds ? [] : SpaceScan.clouds(of: world.home, seenFrom: location)
        look = (flag, ground.context.hold("Looks at where the room on the disk went") { flag.set() })
        (isLooking, progress) = (true, nil)
        let (steps, report) = AsyncStream.makeStream(of: Headway.self, bufferingPolicy: .bufferingNewest(1))
        Task { [weak self] in
            for await step in steps { if self?.look?.flag === flag { self?.progress = step } }
        }
        Task { [weak self] in
            let map = await background { world.look(location, clouds, { report.yield($0) }, { flag.isSet }) }
            report.finish()
            self?.took(map, flag)
        }
    }

    private func took(_ map: SpaceMap?, _ flag: Flag) {
        guard look?.flag === flag else { return }
        stop()
        if let map { show(map) }
    }

    /// Shows a map, whoever took it.
    func show(_ map: SpaceMap) {
        self.map = map
        gone = [:]
        trail = [map.root]
        ground.measure()
    }

    func stop() {
        let hold = look?.hold
        look = nil
        hold?.release()
        isLooking = false
    }

    // MARK: Ways

    /// What the arrow keys picked.
    var pickedNode: Node? {
        picked.flatMap { index in shown.flatMap { $0.children.indices.contains(index) ? $0.children[index] : nil } }
    }

    /// Moves the pick up or down the list, and lets go of it with nil.
    func pick(_ step: Int?) {
        guard let step, let count = shown?.children.count, count > 0 else { return picked = nil }
        picked = min(max((picked ?? (step > 0 ? -1 : count)) + step, 0), count - 1)
    }

    /// Picks a line itself: a file has nothing to go into, but the ways on from it are in the composer.
    func pick(_ node: Node) {
        picked = shown?.children.firstIndex { $0 === node }
    }

    private func holds(_ node: Node) -> Bool { shown?.children.contains { $0 === node } == true }

    func canEnter(_ node: Node) -> Bool { node.isFolder && !node.children.isEmpty }

    /// Goes into a folder of the one that is shown.
    func enter(_ node: Node) {
        if canEnter(node), holds(node) { trail.append(node) }
    }

    /// Goes back up to a folder of the trail.
    func leave(to depth: Int) {
        if (0..<max(trail.count - 1, 0)).contains(depth) { trail.removeSubrange((depth + 1)...) }
    }

    func reveal(_ node: Node) {
        if let url = location(of: node) { ground.world.reveal(url) }
    }

    // MARK: Trash

    /// An app among the folders of apps: it goes from the page that knows what it left behind.
    func app(_ node: Node) -> URL? {
        location(of: node).flatMap { Location.isInstalledApp($0.path, in: ground.world.appFolders.map(\.path)) ? $0 : nil }
    }

    /// Whether something may go to the Trash from here.
    func canTrash(_ node: Node) -> Bool {
        guard !node.isCloud, bin.work == nil, let url = location(of: node) else { return false }
        return Remover.isOffered(url, home: ground.world.home, appFolders: ground.world.appFolders)
    }

    /// Moves something the map shows to the Trash, from where it can be put back.
    func trash(_ node: Node) {
        guard holds(node), canTrash(node), let url = location(of: node) else { return }
        bin.take([Bin.Errand(junk: Junk(url: url, bytes: node.bytes), fate: .trashed, roots: [ground.world.home] + ground.world.appFolders)])
    }

    /// Something left its place: the map is put right instead of looked at again.
    func left(_ errand: Bin.Errand, _ thrown: Bin.Thrown?) {
        guard let map else { return }
        for url in errand.junk.urls {
            guard let path = SpaceScan.path(of: url, seenFrom: map.location) else { continue }
            // Of several things nobody knows how much each took, unless the map has a line for it.
            let node = SpaceScan.take(path, bytes: errand.junk.urls.count == 1 ? errand.junk.bytes : 0, from: map.root)
            gone[url] = node
            if let place = thrown?.moved.first(where: { $0.from == url })?.to { put(node, at: place, of: map) }
        }
        settle(map)
    }

    /// Something came back from the Trash.
    func back(_ thrown: Bin.Thrown) {
        guard let map else { return }
        for moved in thrown.moved {
            guard let node = gone.removeValue(forKey: moved.from) else { continue }
            if let path = SpaceScan.path(of: moved.to, seenFrom: map.location) { SpaceScan.take(path, bytes: node.bytes, from: map.root) }
            put(node, at: moved.from, of: map)
        }
        settle(map)
    }

    private func put(_ node: Node, at url: URL, of map: SpaceMap) {
        if let folder = SpaceScan.path(of: url.deletingLastPathComponent(), seenFrom: map.location) { SpaceScan.put(node, into: folder, of: map.root) }
    }

    /// Shows the map as it is now. Whoever stood in a folder that left stands in the one above.
    private func settle(_ map: SpaceMap) {
        var way = [map.root]
        for node in trail.dropFirst() {
            guard way[way.count - 1].children.contains(where: { $0 === node }) else { break }
            way.append(node)
        }
        trail = way
    }
}

// MARK: Words

extension Atlas {
    var headline: Headline {
        if isLooking { return Headline(title: "Looking where the room went.", detail: progress.map(Sweep.text) ?? "It changes nothing.") }
        guard let map, let folder = shown else { return Headline(title: ground.room ?? "Where did the room go?", detail: "A look shows what takes the rest.") }
        let size = Bytes.text(folder.bytes)
        guard trail.count == 1 || map.root.bytes == 0 else {
            return Headline(title: "\(folder.name) takes \(size).", detail: "\(Self.percent(folder.bytes, of: map.root.bytes)) of \(isHome ? "your home" : isDisk ? "the disk" : map.root.name).")
        }
        guard isHome, let volume = ground.volume else { return Headline(title: isDisk ? "\(size) is taken." : "\(folder.name) takes \(size).", detail: ground.room) }
        // A home folder is not the whole disk: what it does not explain is said, not left out.
        let elsewhere = max(volume.total - volume.free - folder.bytes, 0)
        return Headline(title: "Your home takes \(size).", detail: "\(Bytes.text(volume.free)) is free, \(Bytes.text(elsewhere)) more lies elsewhere on the disk.")
    }

    /// The top of a map by what it is, not by the name of its folder.
    func name(of node: Node) -> String {
        guard let map, node === map.root else { return node.name }
        return isDisk ? "Disk" : isHome ? "Home" : node.name
    }

    static func percent(_ part: Int64, of whole: Int64) -> String {
        guard whole > 0 else { return "0 %" }
        let share = Double(part) / Double(whole) * 100
        return share < 1 ? "Under 1 %" : "\(Int(share.rounded())) %"
    }
}
