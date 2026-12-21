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
        /// Who offers it: the name of a module, or of the app itself.
        public let group: String
        /// What it does, drawn; nil leaves it to the sign of whoever offers it.
        public let icon: Command.Icon?
        /// The keys it has until the user chooses others; nil if it comes without any.
        public let fallback: Shortcut?
        /// The keys it has right now; nil if it has none.
        public internal(set) var shortcut: Shortcut?
        /// Keys it should have but could not get, because something else on this Mac holds them.
        public internal(set) var missed: Shortcut?

        /// Whether the user gave it other keys than it came with, or took them away.
        public var isChanged: Bool { shortcut != fallback && missed == nil }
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
    public func offer(_ id: String, _ title: String, group: String, icon: Command.Icon? = nil, fallback: Shortcut? = nil,
                      action: @escaping @MainActor () -> Void) {
        withdraw(id)
        let hotkey = Hotkey(action: action)
        hotkeys[id] = hotkey
        var entry = Entry(id: id, title: title, group: group, icon: icon, fallback: fallback, shortcut: chosen[id] ?? fallback)
        // Keys that are already spoken for are not taken a second time, by this app or any other.
        if let keys = entry.shortcut, entries.contains(where: { $0.shortcut == keys }) || !register(hotkey, keys) {
            entry.shortcut = nil
            entry.missed = keys
        }
        // Entries of one group stand together, in the order they were offered.
        let index = entries.lastIndex { $0.group == group }.map { $0 + 1 } ?? entries.count
        entries.insert(entry, at: index)
    }

    /// Takes a shortcut off the list and gives its keys back.
    public func withdraw(_ id: String) {
        if let hotkey = hotkeys.removeValue(forKey: id) { _ = register(hotkey, nil) }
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
        guard let refusal = assign(shortcut, to: id) else {
            chosen[id] = .some(shortcut)
            save()
            return nil
        }
        return refusal
    }

    /// Gives an entry the keys it came with again, and forgets what the user chose for it.
    @discardableResult
    public func reset(_ id: String) -> Refusal? {
        guard let entry = entries.first(where: { $0.id == id }) else { return nil }
        if let refusal = assign(entry.fallback, to: id) { return refusal }
        chosen[id] = nil
        save()
        return nil
    }

    private func assign(_ shortcut: Shortcut?, to id: String) -> Refusal? {
        guard let index = entries.firstIndex(where: { $0.id == id }), let hotkey = hotkeys[id] else { return nil }
        if let shortcut, let other = entries.first(where: { $0.id != id && $0.shortcut == shortcut }) { return .own(other.title) }
        guard register(hotkey, shortcut) else {
            // Refused: the entry keeps what it had.
            _ = register(hotkey, entries[index].shortcut)
            return .foreign
        }
        entries[index].shortcut = shortcut
        entries[index].missed = nil
        return nil
    }

    private func save() {
        guard let store else { return }
        // Nothing chosen any more leaves no file behind.
        if chosen.isEmpty { try? FileManager.default.removeItem(at: store.file) } else { try? store.save(chosen) }
    }
}
