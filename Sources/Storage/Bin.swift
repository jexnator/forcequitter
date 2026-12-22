import Foundation
import ModuleKit
import Observation
import StorageCore

/// Takes things off the disk for all three pages, and brings back what went to the Trash.
@MainActor
@Observable
final class Bin {
    /// One thing to take away, and what becomes of it.
    struct Errand: Sendable {
        let junk: Junk
        let fate: Fate
        /// The only folders anything of it is removed from.
        let roots: [URL]
        /// The copy that stays. If that one is gone, this is the last of its kind and stays itself.
        var twin: URL?
    }

    /// Something that lies in the Trash now and can be put back from there.
    struct Thrown: Equatable, Sendable {
        let junk: Junk
        let moved: [Remover.Moved]
        let bytes: Int64
        /// The same thing as it lies in the Trash.
        let inTrash: Junk

        init(_ junk: Junk, _ moved: [Remover.Moved], bytes: Int64, at time: Int) {
            self.junk = junk
            self.moved = moved
            self.bytes = bytes
            inTrash = Junk(url: moved[0].to, urls: moved.map(\.to), title: junk.title, bytes: bytes, last: .thrown(time))
        }
    }

    /// Why something is still where it was.
    enum Stay: Equatable, Sendable {
        /// Its app is open.
        case used
        /// The other copies are gone.
        case last
        /// macOS holds it, or it belongs to somebody else.
        case held
    }

    struct Outcome: Equatable, Sendable {
        struct Left: Equatable, Sendable {
            let junk: Junk
            let why: Stay
        }

        /// Room that is free now.
        var freed: Int64 = 0
        var thrown: [Thrown] = []
        var stayed: [Left] = []

        var trashed: Int64 { thrown.reduce(0) { $0 + $1.bytes } }
    }

    /// How far it is.
    struct Work: Equatable {
        var done = 0
        let count: Int
        /// What it is at.
        var title: String
    }

    private(set) var work: Work?
    /// What the last cleaning did. It stands until something else is ticked, scanned or taken away.
    private(set) var outcome: Outcome?
    /// The room of what went to the Trash can be freed. Not in the first moment: the button for
    /// it appears where the one that cleans was, and a double click is no decision.
    private(set) var canFree = false
    /// What this app threw away since it runs, by where it lies in the Trash.
    private(set) var thrown: [Junk.ID: Thrown] = [:]

    /// Something left its place, or came back to it: the pages put their pictures right.
    @ObservationIgnored var onLeft: (Errand, Thrown?) -> Void = { _, _ in }
    @ObservationIgnored var onBack: (Thrown) -> Void = { _ in }
    @ObservationIgnored private let ground: Ground
    @ObservationIgnored private var flag: Flag?

    init(ground: Ground) {
        self.ground = ground
    }

    /// Takes things away one after the other. What is in use by now, or could not be told apart
    /// from the last copy of something, stays.
    /// - Parameter freed: Room that was freed before, and belongs to the same cleaning.
    func take(_ errands: [Errand], after freed: Int64 = 0) {
        guard work == nil, !errands.isEmpty else { return }
        ground.readApps()
        let world = ground.world, running = ground.running, flag = Flag(), now = world.now()
        let (steps, report) = AsyncStream.makeStream(of: Step.self)
        self.flag = flag
        ground.hush()
        dismiss()
        work = Work(count: errands.count, title: errands[0].junk.title)
        let hold = ground.context.hold("Takes away what was ticked") { flag.set() }
        DispatchQueue.global(qos: .userInitiated).async {
            for errand in errands where !flag.isSet { report.yield(Self.step(errand, running, world, now)) }
            report.finish()
        }
        Task { [weak self] in
            var outcome = Outcome(freed: freed)
            for await step in steps { self?.took(step, of: errands, into: &outcome) }
            hold.release()
            self?.ended(outcome)
        }
    }

    /// Lets the thing at hand be finished and leaves the rest.
    func stop() {
        flag?.set()
    }

    func dismiss() {
        outcome = nil
        canFree = false
    }

    private struct Step: Sendable {
        let errand: Errand
        var bytes: Int64 = 0
        var thrown: Thrown?
        var stay: Stay?
    }

    nonisolated private static func step(_ errand: Errand, _ running: Running, _ world: StorageModel.World, _ now: Int) -> Step {
        let junk = errand.junk, way: Remover.Way = errand.fate == .trashed ? .trash : .forGood
        if let owner = junk.owner, running.uses(owner) { return Step(errand: errand, stay: .used) }
        if let twin = errand.twin, !world.isThere(twin) { return Step(errand: errand, stay: .last) }
        var result = Remover.Result(), rest = junk.urls
        // The app before what belongs to it: one that stays needs its data.
        if junk.isApp, rest.first == junk.url {
            result = world.remove([rest.removeFirst()], way, errand.roots)
            guard result.stayed.isEmpty else { return Step(errand: errand, stay: .held) }
        }
        // A job launchd still has loaded would keep running from a file that is gone: it is taken
        // out first, by the name its own file gives it.
        for url in rest where url.deletingLastPathComponent().lastPathComponent == "LaunchAgents" {
            if let label = Leftovers.label(of: url) { world.unload(label) }
        }
        let others = world.remove(rest, way, errand.roots), moved = result.moved + others.moved
        let bytes = max(junk.bytes - others.stayed.reduce(0) { $0 + world.size($1) { false } }, 0)
        return Step(errand: errand, bytes: bytes, thrown: moved.isEmpty ? nil : Thrown(junk, moved, bytes: bytes, at: now), stay: others.stayed.isEmpty ? nil : .held)
    }

    private func took(_ step: Step, of errands: [Errand], into outcome: inout Outcome) {
        let done = (work?.done ?? 0) + 1
        work = Work(done: done, count: errands.count, title: errands[min(done, errands.count - 1)].junk.title)
        if let stay = step.stay { outcome.stayed.append(.init(junk: step.errand.junk, why: stay)) }
        guard step.stay == nil || step.bytes > 0 else { return }
        if let thing = step.thrown {
            outcome.thrown.append(thing)
            thrown[thing.inTrash.id] = thing
        } else {
            outcome.freed += step.bytes
            thrown[step.errand.junk.id] = nil
        }
        onLeft(step.errand, step.thrown)
        ground.measure()
    }

    private func ended(_ outcome: Outcome) {
        flag = nil
        work = nil
        ground.measure()
        if outcome.freed > 0 { ground.change { $0.last = .init(bytes: outcome.freed, time: ground.world.now()) } }
        if outcome.freed + outcome.trashed > 0 { ground.context.host.acknowledge() }
        self.outcome = outcome
        ground.context.after(0.7) { [weak self] in self?.canFree = self?.outcome?.thrown.isEmpty == false }
        if !ground.isOnScreen, let headline { ground.context.host.announce(headline) }
    }

    /// Puts back what the last cleaning threw away, or a single thing of it.
    func putBack(_ thing: Thrown? = nil) {
        let things = thing.map { [$0] } ?? outcome?.thrown ?? [], world = ground.world
        guard work == nil, let first = things.first else { return }
        dismiss()
        work = Work(count: things.count, title: first.junk.title)
        Task { [weak self] in
            let stuck = await background { things.map { world.putBack($0.moved) } }
            self?.cameBack(zip(things, stuck).filter { $1.isEmpty }.map(\.0), of: things.count)
        }
    }

    private func cameBack(_ things: [Thrown], of count: Int) {
        work = nil
        for thing in things {
            thrown[thing.inTrash.id] = nil
            onBack(thing)
        }
        ground.measure()
        let missing = count - things.count
        if missing > 0 {
            return ground.say(Headline(title: missing == 1 ? "One thing did not go back." : "\(missing) things did not go back.",
                                       detail: "Something new has taken the place, or it is no longer in the Trash.", isAlert: true))
        }
        ground.say(Headline(title: count == 1 ? "\(things[0].junk.title) is back." : "Everything is back where it was.", detail: "\(Bytes.text(things.reduce(0) { $0 + $1.bytes })) in all."))
    }

    /// Frees the room of what the last cleaning threw away: exactly that leaves the Trash for good.
    func freeRoom() {
        guard canFree, let outcome else { return }
        take(outcome.thrown.map { thing in
            let folders = Set(thing.moved.map { $0.to.deletingLastPathComponent() }).filter(Remover.isTrash)
            return Errand(junk: thing.inTrash, fate: .emptied, roots: Array(folders))
        }, after: outcome.freed)
    }

    /// What the last cleaning did, in words.
    var headline: Headline? {
        guard let outcome else { return nil }
        let trashed = outcome.trashed, name = outcome.thrown.count == 1 ? outcome.thrown[0].junk.title : nil
        if outcome.freed > 0 {
            return Headline(title: "\(Bytes.text(outcome.freed)) freed.", detail: trashed > 0 ? "\(Bytes.text(trashed)) more is in the Trash and can be put back."
                : stayed(outcome) ?? ground.volume.map { "\(Bytes.text($0.free)) is free now." })
        }
        if trashed > 0 {
            return Headline(title: "\(name ?? Bytes.text(trashed)) is in the Trash.", detail: stayed(outcome) ?? (name == nil ? "Put it back, or free the room." : "\(Bytes.text(trashed)). Put it back, or free the room."))
        }
        // An app of the administrator's is the Finder's to remove: it asks for the password.
        if let left = outcome.stayed.first, outcome.stayed.count == 1, left.why == .held, left.junk.isApp {
            return Headline(title: "\(left.junk.title) stayed.", detail: "It is not yours to remove. The Finder asks for a password.", isAlert: true,
                            offer: .init("Show") { [ground] in ground.world.reveal(left.junk.url) })
        }
        return Headline(title: "Nothing was taken away.", detail: stayed(outcome) ?? "It was stopped before anything went.", isAlert: true)
    }

    private func stayed(_ outcome: Outcome) -> String? {
        guard let first = outcome.stayed.first else { return nil }
        let isOne = outcome.stayed.count == 1, who = isOne ? first.junk.title : "\(outcome.stayed.count) things"
        // Several reasons at once are not worth a sentence each.
        guard outcome.stayed.allSatisfy({ $0.why == first.why }) else { return "\(who) stayed: in use, or held by macOS." }
        switch first.why {
        case .used: return "\(who) stayed: \(isOne ? "the app is" : "their apps are") open."
        case .last: return "\(who) stayed: \(isOne ? "it is the last copy" : "they are the last copies")."
        case .held: return "\(who) stayed: macOS holds \(isOne ? "it" : "them")."
        }
    }
}
