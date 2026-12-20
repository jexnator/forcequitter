import ForcequitterKit
import Foundation
import Observation

/// Every shortcut that works in all apps, in one place: what it does, which keys it has, and the
/// way to change them. Modules and the shell offer their shortcuts here instead of registering
/// them on their own, so that the user sees and sets them all in the same list.
@MainActor
@Observable
public final class ShortcutBook {
    /// One shortcut on offer.
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: String
        /// What it does, in the words of a command.
        public let title: String
        /// The keys it has right now; nil if it has none.
        public internal(set) var shortcut: Shortcut?
    }

    /// Why a combination could not be given to an entry.
    public enum Refusal: Equatable, Sendable {
        /// Another entry of this app has it.
        case own(String)
        /// macOS or another app keeps it.
        case foreign
    }

    public private(set) var entries: [Entry] = []
    /// The entry that waits for the next key combination.
    public private(set) var recording: String?

    @ObservationIgnored private var offers: [String: (fallback: Shortcut?, action: @MainActor () -> Void)] = [:]
    @ObservationIgnored private var hotkeys: [String: Hotkey] = [:]
    /// What the user chose: a combination, or none on purpose. An entry that is not in here has
    /// the combination it was offered with.
    @ObservationIgnored private var chosen: [String: Shortcut?]
    @ObservationIgnored private let store: Store<[String: Shortcut?]>?
    @ObservationIgnored private let register: @MainActor (Hotkey, Shortcut?) -> Bool

    /// - Parameters:
    ///   - directory: Where the user's choices are kept; nil keeps them in memory, for previews and tests.
    ///   - register: Gives a combination to macOS. Replaced in tests, where nothing must be taken
    ///     from the Mac the tests run on.
    public init(directory: URL?, register: @escaping @MainActor (Hotkey, Shortcut?) -> Bool = { $0.set($1) }) {
        store = directory.map { Store(file: $0.appending(path: "shortcuts.json")) }
        chosen = store?.load() ?? [:]
        self.register = register
    }

    /// Puts a shortcut on offer and registers it with what the user chose, or else with `fallback`.
    public func offer(_ id: String, _ title: String, fallback: Shortcut? = nil, action: @escaping @MainActor () -> Void) {
        withdraw(id)
        offers[id] = (fallback, action)
        let hotkey = Hotkey(action: action)
        hotkeys[id] = hotkey
        var wanted = chosen[id] ?? fallback
        // Keys that are already spoken for are not taken a second time, by this app or any other.
        if let keys = wanted, entries.contains(where: { $0.shortcut == keys }) || !register(hotkey, keys) { wanted = nil }
        entries.append(Entry(id: id, title: title, shortcut: wanted))
    }

    /// Takes a shortcut off the list and gives its keys back.
    public func withdraw(_ id: String) {
        if let hotkey = hotkeys.removeValue(forKey: id) { _ = register(hotkey, nil) }
        offers[id] = nil
        entries.removeAll { $0.id == id }
        if recording == id { recording = nil }
    }

    /// The keys of an entry as they are written, e.g. "⇧⌘A".
    public func label(_ id: String) -> String? {
        entries.first { $0.id == id }?.shortcut?.label
    }

    /// Waits for the next key combination and gives it to the entry; nil stops waiting.
    public func record(_ id: String?) {
        recording = id.flatMap { id in entries.contains { $0.id == id } ? id : nil }
    }

    /// Gives the combination that was pressed to the entry that waits for one.
    public func take(_ shortcut: Shortcut) -> Refusal? {
        guard let id = recording else { return nil }
        recording = nil
        return set(shortcut, for: id)
    }

    /// Sets the keys of an entry, or takes them away. Nil if that worked.
    @discardableResult
    public func set(_ shortcut: Shortcut?, for id: String) -> Refusal? {
        guard let index = entries.firstIndex(where: { $0.id == id }), let hotkey = hotkeys[id] else { return nil }
        if let shortcut, let other = entries.first(where: { $0.id != id && $0.shortcut == shortcut }) { return .own(other.title) }
        guard register(hotkey, shortcut) else {
            // Refused: the entry keeps what it had.
            _ = register(hotkey, entries[index].shortcut)
            return .foreign
        }
        entries[index].shortcut = shortcut
        chosen[id] = .some(shortcut)
        if let store { try? store.save(chosen) }
        return nil
    }
}
