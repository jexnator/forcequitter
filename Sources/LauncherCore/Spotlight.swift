import Foundation

/// Something that finds files by name and reports what it found, possibly more than once.
@MainActor
public protocol FileSearching: AnyObject {
    /// Starts a search, ending the one before.
    func start(_ text: String)
    func stop()
}

/// Looks things up by name in the index macOS keeps anyway. Forcequitter indexes nothing itself,
/// and nothing runs unless a search is under way.
@MainActor
public final class Spotlight: FileSearching {
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    private let onHits: @MainActor ([Hit]) -> Void

    /// - Parameter onHits: Called with the best matches so far, more than once while results come in.
    public init(onHits: @escaping @MainActor ([Hit]) -> Void) {
        self.onHits = onHits
    }

    public func start(_ text: String) {
        let limit = 8
        stop()
        let query = NSMetadataQuery()
        // The text travels as an argument, never as part of the predicate's own syntax.
        query.predicate = NSPredicate(format: "kMDItemDisplayName CONTAINS[cd] %@", text)
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        // What was opened recently is most likely what is meant.
        query.sortDescriptors = [NSSortDescriptor(key: kMDItemLastUsedDate as String, ascending: false)]
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryGatheringProgress] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] note in
                let isDone = note.name == .NSMetadataQueryDidFinishGathering
                MainActor.assumeIsolated { self?.collect(limit: limit, isDone: isDone) }
            })
        }
        self.query = query
        query.start()
    }

    public func stop() {
        query?.stop()
        query = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    private func collect(limit: Int, isDone: Bool) {
        guard let query else { return }
        query.disableUpdates()
        var hits: [Hit] = []
        // The index also holds mail, contacts and the insides of bundles. Only the first few
        // hundred are looked at; past that the name is too vague to be worth listing.
        for index in 0..<min(query.resultCount, 300) where hits.count < limit {
            guard let item = query.result(at: index) as? NSMetadataItem, let hit = Self.hit(from: item) else { continue }
            hits.append(hit)
        }
        query.enableUpdates()
        // One answer is enough: the palette shows a moment in time, not a live folder.
        if isDone { stop() }
        onHits(hits.sorted { ($0.kind == .app ? 0 : 1) < ($1.kind == .app ? 0 : 1) })
    }

    private static func hit(from item: NSMetadataItem) -> Hit? {
        guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
              let name = item.value(forAttribute: NSMetadataItemDisplayNameKey) as? String else { return nil }
        let types = item.value(forAttribute: kMDItemContentTypeTree as String) as? [String] ?? []
        let isApp = types.contains("com.apple.application-bundle")
        // Files inside bundles and in the Library are parts of programs, not things one opens.
        let parts = path.split(separator: "/")
        guard isApp || !parts.dropLast().contains(where: { $0.hasSuffix(".app") || $0 == "Library" || $0.hasPrefix(".") }),
              !types.contains("com.apple.mail.emlx"), !types.contains("public.contact"), !types.contains("public.calendar-event") else { return nil }
        return Hit(path: path, name: isApp && name.hasSuffix(".app") ? String(name.dropLast(4)) : name,
                   kind: isApp ? .app : types.contains("public.folder") ? .folder : .file)
    }
}
