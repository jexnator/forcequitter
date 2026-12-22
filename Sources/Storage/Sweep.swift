import Foundation
import ModuleKit
import Observation
import StorageCore

/// The state behind the Clean page: one scan over everything, what it found, what of it is
/// ticked, and the way out of the door.
@MainActor
@Observable
final class Sweep {
    enum Stage: Equatable {
        case idle, scanning, found, cleaning, done
    }

    /// Whether what a tick stands for is ticked.
    enum Ticks: Equatable {
        case none, some, all
    }

    /// The room of what is ticked, by what becomes of it.
    struct Sum: Equatable {
        var remade: Int64 = 0, trashed: Int64 = 0, emptied: Int64 = 0

        var total: Int64 { remade + trashed + emptied }
    }

    /// What the last scan found. A shelf that is missing was not looked through.
    private(set) var finds: [Shelf: [Pile]] = [:]
    private(set) var ticked: Set<Junk.ID> = []
    private(set) var isScanning = false
    private(set) var progress: Headway?
    /// All files were seen; what is left is to compare those that look the same.
    private(set) var isComparing = false
    /// The next press cleans: the one before it only asked.
    private(set) var isArmed = false
    /// The shelf that is looked at closer; nil for all of them side by side.
    private(set) var shelf: Shelf?
    /// Narrows down what an open shelf shows.
    var filter = ""

    /// The scan looked at the whole home folder on its way.
    @ObservationIgnored var onMapped: (SpaceMap) -> Void = { _ in }
    @ObservationIgnored private let ground: Ground
    @ObservationIgnored private let bin: Bin
    @ObservationIgnored private var scan: (flag: Flag, hold: Hold)?
    @ObservationIgnored private var armedEnd: Hold?
    /// What was ticked on a shelf before its tick was taken off, to come back with it.
    @ObservationIgnored private var rested: [Shelf: Set<Junk.ID>] = [:]
    /// What left the shelves, to go back to its place if it is put back.
    @ObservationIgnored private var gone: [Junk.ID: [(kind: Kind, roots: [URL], items: [Junk])]] = [:]

    init(ground: Ground, bin: Bin) {
        self.ground = ground
        self.bin = bin
    }

    var stage: Stage {
        isScanning ? .scanning : bin.work != nil ? .cleaning : bin.outcome != nil ? .done : finds.isEmpty ? .idle : .found
    }

    // MARK: Scan

    /// Looks for everything that can go. Nothing is changed.
    func start() {
        guard !isScanning, bin.work == nil, ground.canLook() else { return }
        ground.readApps()
        let flag = Flag(), world = ground.world, now = world.now()
        let subject = Scan.Subject(home: world.home, appFolders: world.appFolders, system: world.systemLibrary, running: ground.running,
                                   countsClouds: ground.settings.countsClouds, isKnown: world.isKnown, lastOpened: world.lastOpened)
        ground.hush()
        bin.dismiss()
        close()
        // What was ticked by hand keeps its tick if it is found again.
        let before = ticked
        (finds, ticked, rested, gone) = ([:], [], [:], [:])
        (isScanning, isComparing, progress) = (true, false, nil)
        scan = (flag, ground.context.hold("Looks for what can go") { flag.set() })
        let (news, report) = AsyncStream.makeStream(of: Scan.News.self)
        DispatchQueue.global(qos: .userInitiated).async {
            world.scan(subject, now, { flag.isSet }) { report.yield($0) }
            report.finish()
        }
        Task { [weak self] in
            for await item in news { self?.heard(item, flag, before) }
            self?.ended(flag)
        }
    }

    private func heard(_ news: Scan.News, _ flag: Flag, _ before: Set<Junk.ID>) {
        guard scan?.flag === flag else { return }
        switch news {
        case .progress(let progress): self.progress = progress
        case .mapped(let map):
            isComparing = true
            onMapped(map)
        case .found(let shelf, let piles):
            for pile in piles {
                ticked.formUnion(pile.items.filter { isOffered($0, pile) && (before.contains($0.id) || isSuggested($0, pile)) }.map(\.id))
                leaveOne(of: pile)
            }
            finds[shelf] = piles
        }
    }

    private func ended(_ flag: Flag) {
        guard let scan, scan.flag === flag else { return }
        let wasCalledOff = flag.isSet
        finish()
        // Somebody went on with something else meanwhile: they are told where they are now.
        guard !wasCalledOff, !ground.isOnScreen else { return }
        let headline = headline
        ground.context.host.announce(Headline(title: headline.title, detail: headline.detail, offer: .init("Show") { [host = ground.context.host] in
            host.way(to: "storage", "clean")?()
            host.reveal()
        }))
    }

    /// Ends the scan. What it found until then is right, and stays.
    func stop() {
        guard scan != nil else { return }
        finish()
    }

    private func finish() {
        let hold = scan?.hold
        scan = nil
        hold?.release()
        isScanning = false
        ground.measure()
        review()
    }

    /// Apps were opened or quit since the scan: their caches change sides between those that can
    /// go and those in use.
    func review() {
        guard !isScanning, bin.work == nil, let piles = finds[.junk] else { return }
        let moves = [Kind.caches, .inUse].flatMap { kind in
            piles.first { $0.kind == kind }.map { pile in pile.items.filter { $0.owner.map(ground.running.uses) == (kind == .caches) }.map { ($0, pile) } } ?? []
        }
        guard !moves.isEmpty else { return }
        disarm()
        for (item, pile) in moves {
            let isFree = pile.kind == .inUse
            for index in finds[.junk]?.indices ?? 0..<0 where finds[.junk]?[index].kind == pile.kind { finds[.junk]?[index].items.removeAll { $0.id == item.id } }
            put(item, isFree ? .caches : .inUse, roots: pile.roots)
            if isFree, isSuggested(item, Pile(kind: .caches, items: [item], roots: pile.roots)) { ticked.insert(item.id) } else { ticked.remove(item.id) }
        }
        finds[.junk]?.removeAll(where: \.items.isEmpty)
    }

    /// Asks the app to quit that keeps something from going.
    func quit(_ app: AppBundle) { ground.quit(app, freeing: "its caches") }

    // MARK: Ticks

    /// Whether something can be ticked at all. What only macOS or another app may shrink is shown.
    func isOffered(_ item: Junk, _ pile: Pile) -> Bool { pile.fate(of: item) != .kept }

    /// What comes back by itself is ticked, unless the user once took the tick off.
    private func isSuggested(_ item: Junk, _ pile: Pile, afresh: Bool = false) -> Bool {
        pile.fate(of: item) == .remade && (afresh || !ground.settings.spared.contains(pile.id) && !ground.settings.spared.contains(item.id))
    }

    func ticks(of pile: Pile) -> Ticks { ticks(of: [pile]) }
    func ticks(of shelf: Shelf) -> Ticks { ticks(of: finds[shelf] ?? []) }

    private func ticks(of piles: [Pile]) -> Ticks {
        var on = 0, all = 0
        for pile in piles {
            let items = pile.items.filter { isOffered($0, pile) }
            on += items.count { ticked.contains($0.id) }
            // One of each group of copies always stays without a tick.
            all += items.count - (pile.kind == .duplicates ? pile.copies.count : 0)
        }
        return on == 0 ? .none : on >= all ? .all : .some
    }

    func toggle(_ item: Junk, in pile: Pile) {
        guard isOffered(item, pile), change() else { return }
        if ticked.remove(item.id) != nil {
            if pile.fate(of: item) == .remade { ground.change { $0.spared.insert(item.id) } }
            return
        }
        ticked.insert(item.id)
        if ground.settings.spared.contains(item.id) { ground.change { $0.spared.remove(item.id) } }
        leaveOne(of: pile, but: item)
    }

    /// Takes the ticks off a whole kind, or sets all of them.
    func toggle(_ pile: Pile) {
        guard change() else { return }
        let isOn = ticks(of: pile) == .none
        if isOn {
            ticked.formUnion(pile.kind == .duplicates ? pile.copies.flatMap { $0.dropFirst() }.map(\.id) : pile.items.filter { isOffered($0, pile) }.map(\.id))
        } else {
            ticked.subtract(pile.items.map(\.id))
        }
        spare([pile], !isOn)
    }

    /// Takes the ticks off a shelf, and sets them again the way they were. Where nothing was
    /// ticked yet, what is safe to go gets them; if that is for the user to say, the shelf opens.
    func toggle(_ shelf: Shelf) {
        guard let piles = finds[shelf], change() else { return }
        let ids = Set(piles.flatMap { pile in pile.items.filter { isOffered($0, pile) }.map(\.id) }), on = ticked.intersection(ids)
        guard on.isEmpty else {
            rested[shelf] = on
            ticked.subtract(on)
            return spare(piles, true)
        }
        let before = rested[shelf]?.intersection(ids) ?? []
        let suggested = shelf.isPicked ? [] : shelf.isRemade ? Set(piles.flatMap { pile in pile.items.filter { isSuggested($0, pile, afresh: true) }.map(\.id) }) : ids
        let next = before.isEmpty ? suggested : before
        guard !next.isEmpty else { return open(shelf) }
        ticked.formUnion(next)
        spare(piles, false)
    }

    /// Remembers for the next scan that whole kinds are not to be ticked, or are again.
    private func spare(_ piles: [Pile], _ isSpared: Bool) {
        let remade = piles.filter { $0.kind.fate == .remade }
        guard !remade.isEmpty else { return }
        ground.change { settings in
            // The name of the kind stands for all of its things.
            settings.spared.subtract(remade.flatMap { [$0.id] + $0.items.map(\.id) })
            if isSpared { settings.spared.formUnion(remade.map(\.id)) }
        }
    }

    /// Of files with the same content one always stays: if all of them were ticked, the first one
    /// that was not ticked just now loses its tick.
    private func leaveOne(of pile: Pile, but latest: Junk? = nil) {
        guard pile.kind == .duplicates else { return }
        for copies in pile.copies where copies.allSatisfy({ ticked.contains($0.id) }) {
            if let other = copies.first(where: { $0.id != latest?.id }) { ticked.remove(other.id) }
        }
    }

    /// Something is ticked or not any more: what stood for the ticks as they were is over.
    /// False while things are being taken away.
    private func change() -> Bool {
        guard bin.work == nil else { return false }
        disarm()
        ground.hush()
        bin.dismiss()
        return true
    }

    // MARK: Shelves

    /// Looks at a shelf closer, if a scan got to it.
    func open(_ shelf: Shelf) {
        guard finds[shelf]?.isEmpty == false else { return }
        disarm()
        filter = ""
        self.shelf = shelf
    }

    func close() {
        disarm()
        filter = ""
        shelf = nil
    }

    /// What an open shelf shows: all of a kind, or what holds the text that was typed.
    func items(of pile: Pile) -> [Junk] {
        let needle = filter.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return pile.items }
        func holds(_ text: String) -> Bool { text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        // A copy is looked at beside the others.
        if pile.kind == .duplicates { return pile.copies.filter { $0.contains { holds($0.title) || holds($0.place) } }.flatMap { $0 } }
        return pile.items.filter { holds($0.title) || holds($0.place) }
    }

    /// The room of all that can go, on one shelf or on all of them.
    func bytes(on shelf: Shelf? = nil) -> Int64 {
        piles(on: shelf).filter { $0.kind.fate != .kept }.reduce(0) { $0 + $1.bytes }
    }

    func selection(on shelf: Shelf? = nil) -> Sum {
        piles(on: shelf).reduce(into: Sum()) { sum, pile in
            for item in pile.items where ticked.contains(item.id) {
                switch pile.fate(of: item) {
                case .remade: sum.remade += item.bytes
                case .trashed: sum.trashed += item.bytes
                case .emptied: sum.emptied += item.bytes
                case .kept: break
                }
            }
        }
    }

    private func piles(on shelf: Shelf?) -> [Pile] {
        shelf.map { finds[$0] ?? [] } ?? Shelf.allCases.flatMap { finds[$0] ?? [] }
    }

    // MARK: Clean

    /// Takes away what is ticked, on one shelf or on all of them. What comes back by itself is
    /// gone at once, the rest goes to the Trash. Only what lies in the Trash already is asked
    /// for twice: nothing brings that back.
    func clean(_ shelf: Shelf? = nil) {
        let errands = piles(on: shelf).flatMap { pile in
            pile.items.filter { ticked.contains($0.id) && isOffered($0, pile) }.compactMap { item -> Bin.Errand? in
                guard let twin = item.twin else { return Bin.Errand(junk: item, fate: pile.fate(of: item), roots: pile.roots) }
                let keeper = pile.items.first { $0.twin == twin && !ticked.contains($0.id) }
                return keeper.map { Bin.Errand(junk: item, fate: pile.fate(of: item), roots: pile.roots, twin: $0.url) }
            }
        }
        guard !errands.isEmpty, !isScanning, bin.work == nil else { return }
        guard isArmed || !errands.contains(where: { $0.fate == .emptied }) else { return arm() }
        disarm()
        bin.take(errands)
    }

    private func arm() {
        ground.hush()
        isArmed = true
        armedEnd?.release()
        armedEnd = ground.context.after(6) { [weak self] in self?.isArmed = false }
    }

    func disarm() {
        armedEnd?.release()
        armedEnd = nil
        isArmed = false
    }

    /// Something left the disk, or went to the Trash: it goes off its shelf, and with it all that
    /// lay in it.
    func left(_ errand: Bin.Errand, _ thrown: Bin.Thrown?) {
        let path = errand.junk.id
        func isGone(_ item: Junk) -> Bool { item.id == path || item.id.hasPrefix(path + "/") }
        for (shelf, piles) in finds {
            var isTouched = false
            let rest = piles.compactMap { pile -> Pile? in
                guard pile.items.contains(where: isGone) else { return pile }
                isTouched = true
                var rest = pile
                rest.items.removeAll(where: isGone)
                // The last of several copies is no copy any more.
                if pile.kind == .duplicates { rest.items = rest.copies.filter { $0.count > 1 }.flatMap { $0 } }
                let left = Set(rest.items.map(\.id)), taken = pile.items.filter { !left.contains($0.id) }
                gone[path, default: []].append((pile.kind, pile.roots, taken))
                ticked.subtract(taken.map(\.id))
                return rest.items.isEmpty ? nil : rest
            }
            if isTouched { finds[shelf] = rest }
        }
        // On the shelf of the Trash it is seen where it went.
        if let thrown, finds[.trash] != nil { put(thrown.inTrash, .trash, roots: [thrown.inTrash.url.deletingLastPathComponent()]) }
        if let shelf, finds[shelf]?.isEmpty != false { close() }
    }

    /// Something came back from the Trash: it is found where it was, without a tick.
    func back(_ thrown: Bin.Thrown) {
        for index in finds[.trash]?.indices ?? 0..<0 { finds[.trash]?[index].items.removeAll { $0.id == thrown.inTrash.id } }
        finds[.trash]?.removeAll(where: \.items.isEmpty)
        ticked.remove(thrown.inTrash.id)
        for (kind, roots, items) in gone.removeValue(forKey: thrown.junk.id) ?? [] {
            for item in items { put(item, kind, roots: roots) }
        }
    }

    private func put(_ item: Junk, _ kind: Kind, roots: [URL]) {
        var piles = finds[kind.shelf] ?? []
        if let index = piles.firstIndex(where: { $0.kind == kind }) {
            // Beside its copies, or by its size.
            let place = item.twin.flatMap { twin in piles[index].items.lastIndex { $0.twin == twin }.map { $0 + 1 } } ?? (item.twin == nil ? piles[index].items.firstIndex { $0.bytes < item.bytes } : nil)
            piles[index].items.insert(item, at: place ?? piles[index].items.endIndex)
        } else {
            piles.insert(Pile(kind: kind, items: [item], roots: roots), at: kind == .caches ? 0 : piles.endIndex)
        }
        finds[kind.shelf] = piles
    }
}

// MARK: Words

extension Sweep {
    var headline: Headline {
        switch stage {
        case .idle:
            let last = ground.settings.last.map { "The last cleaning freed \(Bytes.text($0.bytes)), \(Ago.text($0.time, now: ground.world.now()))." }
            return Headline(title: "One scan finds what can go.", detail: last ?? "It goes through your files and apps, and changes nothing.")
        case .scanning:
            return Headline(title: "Looking for what can go.", detail: isComparing ? "Comparing files that look the same." : progress.map(Self.text) ?? "It changes nothing.")
        case .cleaning:
            let work = bin.work
            return Headline(title: "Cleaning.", detail: work.map { $0.count == 1 ? $0.title : "\($0.title), \(min($0.done + 1, $0.count)) of \($0.count)" })
        case .done: return bin.headline ?? Headline(title: "Done.")
        case .found: return shelf.map(headline) ?? found
        }
    }

    static func text(_ progress: Headway) -> String {
        "\(progress.entries.formatted()) files and folders so far" + (progress.place.isEmpty ? "." : ", now in \(progress.place).")
    }

    private var found: Headline {
        let all = bytes(), sum = selection(), rest = all - sum.total
        guard all > 0 else { return Headline(title: "Nothing worth cleaning.", detail: ground.room) }
        if isArmed { return question(sum) }
        guard sum.total > 0 else { return Headline(title: "\(Bytes.text(all)) is yours to decide.", detail: "Nothing is ticked. Open a line to see what it holds.") }
        guard sum.total == sum.remade else { return Headline(title: "\(Bytes.text(sum.total)) can go.", detail: fates(sum)) }
        return Headline(title: "\(Bytes.text(sum.total)) can go right away.", detail: rest > 0 ? "It comes back by itself. \(Bytes.text(rest)) more is yours to decide." : fates(sum))
    }

    private func headline(of shelf: Shelf) -> Headline {
        let all = bytes(on: shelf), sum = selection(on: shelf)
        if isArmed { return question(sum) }
        guard all > 0 else { return Headline(title: shelf.title, detail: "Shown only. Nothing here is Storage's to clean.") }
        return Headline(title: "\(shelf.title): \(Bytes.text(all))", detail: sum.total == 0 ? "Tick what can go." : sum.total == all && sum.remade == all ? "All of it comes back by itself." : "\(Bytes.text(sum.total)) ticked. " + fates(sum))
    }

    private func question(_ sum: Sum) -> Headline {
        Headline(title: "Empty \(Bytes.text(sum.emptied)) from the Trash?", detail: "Nothing brings it back. Press again.", isAlert: true)
    }

    /// What becomes of what is ticked.
    private func fates(_ sum: Sum) -> String {
        if sum.total == sum.remade { return "It comes back by itself when it is needed." }
        if sum.total == sum.trashed { return "It goes to the Trash and can be put back." }
        if sum.total == sum.emptied { return "It leaves the Trash for good." }
        let parts = [sum.remade > 0 ? "\(Bytes.text(sum.remade)) is freed at once" : nil, sum.trashed > 0 ? "\(Bytes.text(sum.trashed)) goes to the Trash" : nil,
                     sum.emptied > 0 ? "\(Bytes.text(sum.emptied)) leaves the Trash for good" : nil]
        return parts.compactMap { $0 }.formatted(.list(type: .and, width: .standard).locale(Locale(identifier: "en_US"))) + "."
    }

    /// What lies on a shelf in one line, the largest first: kinds where there are several, or else
    /// the things. What can only be looked at comes last. In several versions, the longest first,
    /// for a row to take the one that fits.
    func summary(of shelf: Shelf) -> [String] {
        guard let piles = finds[shelf], !piles.isEmpty else { return [] }
        guard shelf.isRemade else {
            let offered = piles.filter { $0.kind.fate != .kept }
            return Self.lines((offered.isEmpty ? piles : offered).flatMap { $0.kind == .duplicates ? $0.copies.map { $0[0] } : $0.items }.sorted { $0.bytes > $1.bytes }.map(\.title))
        }
        return Self.lines(piles.sorted { ($0.kind.fate == .kept ? 1 : 0, $1.bytes) < ($1.kind.fate == .kept ? 1 : 0, $0.bytes) }.map(\.kind.short)).map { line in
            // "iPhone software" begins small on purpose.
            line.dropFirst().first?.isUppercase == true ? line : line.prefix(1).uppercased() + line.dropFirst()
        }
    }

    /// Fewer and fewer names, and how many more there are.
    private static func lines(_ names: [String]) -> [String] {
        (1...min(names.count, 5)).reversed().map { count in names.prefix(count).joined(separator: ", ") + (names.count > count ? " and \(names.count - count) more" : "") }
    }

    /// What helps to decide beside the name: what to know about it, what goes with it, or where it lies.
    func detail(of item: Junk, in pile: Pile) -> String {
        if let warning = item.warning { return warning }
        let more = item.urls.count - 1
        return switch pile.kind {
        case .unused where more > 0: more == 1 ? "1 leftover goes with it" : "\(more) leftovers go with it"
        case .orphans where more > 0: "\(more + 1) things in the Library"
        case .trash, .others: item.last?.text(now: ground.world.now()) ?? ""
        default: item.place
        }
    }

    /// When something was last of use, in short. What comes back by itself needs no date to decide.
    func age(of item: Junk, in pile: Pile) -> String? {
        guard pile.kind.fate == .trashed, let last = item.last else { return nil }
        let ago = Ago.text(last.time, now: ground.world.now())
        // Never opened as far as anybody knows: the date alone would claim it was.
        return if case .added = last { "added \(ago)" } else { ago }
    }
}
