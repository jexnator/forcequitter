import CoreGraphics
import Foundation

/// Where one window of an app belongs.
public struct Placement: Codable, Equatable, Sendable {
    public var app: String
    public var appName: String
    /// What the window was called, to find it again among the windows of its app.
    public var title: String
    /// The display it was on, and which one that was in the order of the setup.
    public var desk: DeskIdentity
    public var deskIndex: Int
    /// Points from the top left corner of the part of that display windows may use.
    public var frame: CGRect
    /// The same as shares of that part, for a display of another size.
    public var share: CGRect
    public var isMinimized: Bool

    public init(app: String, appName: String, title: String, desk: DeskIdentity, deskIndex: Int, frame: CGRect, share: CGRect, isMinimized: Bool = false) {
        self.app = app
        self.appName = appName
        self.title = title
        self.desk = desk
        self.deskIndex = deskIndex
        self.frame = frame
        self.share = share
        self.isMinimized = isMinimized
    }
}

/// An arrangement of windows the user gave a name to. It holds one picture per desk setup it
/// was saved on: the same "Work" looks different at home and in the office.
public struct Profile: Codable, Identifiable, Equatable, Sendable {
    public struct Variant: Codable, Equatable, Sendable {
        /// The displays it was saved on, in words.
        public var setup: String
        /// From the front to the back.
        public var placements: [Placement]
        public var savedAt: Date

        public init(setup: String, placements: [Placement], savedAt: Date) {
            self.setup = setup
            self.placements = placements
            self.savedAt = savedAt
        }
    }

    public let id: UUID
    public var name: String
    /// By the key of the setup.
    public var variants: [String: Variant]

    public init(id: UUID = UUID(), name: String, variants: [String: Variant] = [:]) {
        self.id = id
        self.name = name
        self.variants = variants
    }

    /// The picture to use on a setup: the one saved on it, or else the latest one, which is
    /// then placed by proportion.
    public func variant(for setup: Setup) -> (variant: Variant, isExact: Bool)? {
        if let exact = variants[setup.key] { return (exact, true) }
        return variants.values.max { $0.savedAt < $1.savedAt }.map { ($0, false) }
    }
}

/// Turns what is on screen into a profile, and a profile back into places for windows.
public enum Arranger {
    /// A rectangle given in shares of an area, in points, on whole pixels.
    static func place(_ share: CGRect, in area: CGRect) -> CGRect {
        let left = (area.minX + area.width * share.minX).rounded(), top = (area.minY + area.height * share.minY).rounded()
        let right = (area.minX + area.width * share.maxX).rounded(), bottom = (area.minY + area.height * share.maxY).rounded()
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// Whether a window is where it was sent. Apps round to their own grid, a terminal to whole
    /// characters, so a few points do not count.
    static func isSame(_ lhs: CGRect, _ rhs: CGRect, within slack: CGFloat = 12) -> Bool {
        abs(lhs.minX - rhs.minX) <= slack && abs(lhs.minY - rhs.minY) <= slack && abs(lhs.width - rhs.width) <= slack && abs(lhs.height - rhs.height) <= slack
    }

    /// Takes down where every window is, relative to the display it is on.
    public static func capture(_ windows: [OpenWindow], in setup: Setup) -> [Placement] {
        windows.compactMap { window in
            guard let desk = setup.desk(for: window.frame), let index = setup.desks.firstIndex(of: desk), desk.visible.width > 0, desk.visible.height > 0 else { return nil }
            let local = CGRect(x: window.frame.minX - desk.visible.minX, y: window.frame.minY - desk.visible.minY, width: window.frame.width, height: window.frame.height)
            let share = CGRect(x: local.minX / desk.visible.width, y: local.minY / desk.visible.height, width: local.width / desk.visible.width, height: local.height / desk.visible.height)
            return Placement(app: window.app, appName: window.appName, title: window.title, desk: desk.identity, deskIndex: index, frame: local, share: share,
                             isMinimized: window.isMinimized)
        }
    }

    /// Where a placement goes on the displays that are there now. On the display it was saved
    /// on, at its size, it goes back to the point. On any other it takes the same share of the
    /// display that stands in the same place of the setup, or of the main one.
    public static func frame(for placement: Placement, in setup: Setup) -> CGRect? {
        guard !setup.desks.isEmpty else { return nil }
        // Two displays of one make without serial numbers say the same about themselves: the
        // place in the setup then tells them apart.
        let same = setup.desks.indices.filter { setup.desks[$0].identity == placement.desk }
        if let index = same.contains(placement.deskIndex) ? placement.deskIndex : same.first {
            let visible = setup.desks[index].visible
            // The room windows had when it was saved, read back from the two ways the place is kept.
            let width = placement.share.width > 0 ? placement.frame.width / placement.share.width : 0
            let height = placement.share.height > 0 ? placement.frame.height / placement.share.height : 0
            // The same display with other room (another resolution, the Dock elsewhere): by share,
            // so that what filled a third still fills a third.
            guard abs(width - visible.width) < 1, abs(height - visible.height) < 1 else { return place(placement.share, in: visible) }
            return CGRect(x: visible.minX + placement.frame.minX, y: visible.minY + placement.frame.minY, width: placement.frame.width, height: placement.frame.height)
        }
        let desk = setup.desks.indices.contains(placement.deskIndex) ? setup.desks[placement.deskIndex] : setup.desks[0]
        return place(placement.share, in: desk.visible)
    }

    /// Pairs the placements of one app with the windows that app has: first the ones whose
    /// title is the same, then the ones whose title begins alike, then whatever is left, in
    /// order. A window is used once.
    /// - Returns: For each placement, the place in `windows` of its window, or nil if none is left.
    public static func match(_ placements: [Placement], to windows: [OpenWindow]) -> [Int?] {
        var result = [Int?](repeating: nil, count: placements.count), free = Set(windows.indices)
        func assign(where isMatch: (Placement, OpenWindow) -> Bool) {
            for (index, placement) in placements.enumerated() where result[index] == nil {
                guard let found = free.sorted().first(where: { isMatch(placement, windows[$0]) }) else { continue }
                result[index] = found
                free.remove(found)
            }
        }
        assign { !$0.title.isEmpty && $0.title == $1.title }
        // A document's title changes at its end ("notes.txt — Edited"); what it begins with stays.
        assign { stem($0.title).count >= 4 && stem($0.title) == stem($1.title) }
        assign { _, _ in true }
        return result
    }

    /// What a title begins with, up to where apps start adding to it.
    static func stem(_ title: String) -> String {
        let end = [" — ", " – ", " - ", " | "].compactMap { title.range(of: $0)?.lowerBound }.min() ?? title.endIndex
        return String(title[..<end]).trimmingCharacters(in: .whitespaces)
    }

    /// The apps of a set of placements, each once, in the order they first appear.
    public static func apps(of placements: [Placement]) -> [(app: String, name: String)] {
        var seen = Set<String>()
        return placements.filter { seen.insert($0.app).inserted }.map { ($0.app, $0.appName) }
    }

    /// The same share of another display: for a window that hops from one to the next.
    public static func hop(_ window: CGRect, from: Desk, to: Desk) -> CGRect {
        guard from.visible.width > 0, from.visible.height > 0 else { return to.visible }
        let share = CGRect(x: (window.minX - from.visible.minX) / from.visible.width, y: (window.minY - from.visible.minY) / from.visible.height,
                           width: window.width / from.visible.width, height: window.height / from.visible.height)
        return place(share, in: to.visible)
    }
}
