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
    /// The name of the desktop it was on. Nil in a profile from before desktops were kept, and
    /// for a window that shows on all of them.
    public var desktop: String?

    public init(app: String, appName: String, title: String, desk: DeskIdentity, deskIndex: Int, frame: CGRect, share: CGRect, isMinimized: Bool = false,
                desktop: String? = nil) {
        self.app = app
        self.appName = appName
        self.title = title
        self.desk = desk
        self.deskIndex = deskIndex
        self.frame = frame
        self.share = share
        self.isMinimized = isMinimized
        self.desktop = desktop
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
        /// It goes into place by itself whenever its displays are connected again. Optional in
        /// the file, so that profiles from before it existed still load.
        public var comesBack: Bool?

        public init(setup: String, placements: [Placement], savedAt: Date, comesBack: Bool? = nil) {
            self.setup = setup
            self.placements = placements
            self.savedAt = savedAt
            self.comesBack = comesBack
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
    public static func isSame(_ lhs: CGRect, _ rhs: CGRect, within slack: CGFloat = 12) -> Bool {
        abs(lhs.minX - rhs.minX) <= slack && abs(lhs.minY - rhs.minY) <= slack && abs(lhs.width - rhs.width) <= slack && abs(lhs.height - rhs.height) <= slack
    }

    /// Takes down where every window is, relative to the display it is on.
    public static func capture(_ windows: [OpenWindow], in setup: Setup) -> [Placement] {
        windows.compactMap { window in
            guard let desk = setup.desk(for: window.frame), let index = setup.desks.firstIndex(of: desk), desk.visible.width > 0, desk.visible.height > 0 else { return nil }
            let local = CGRect(x: window.frame.minX - desk.visible.minX, y: window.frame.minY - desk.visible.minY, width: window.frame.width, height: window.frame.height)
            let share = CGRect(x: local.minX / desk.visible.width, y: local.minY / desk.visible.height, width: local.width / desk.visible.width, height: local.height / desk.visible.height)
            return Placement(app: window.app, appName: window.appName, title: window.title, desk: desk.identity, deskIndex: index, frame: local, share: share,
                             isMinimized: window.isMinimized, desktop: window.desktop)
        }
    }

    /// An app that has to go to another desktop.
    public struct Journey: Equatable, Sendable {
        public let app: String
        public let desktop: String
        /// Its windows that are not there yet.
        public let tickets: [Int]
    }

    /// Which apps go to another desktop so that their windows are where a profile holds them.
    /// An app only goes as a whole, so it goes only if that takes no window to a wrong place:
    /// all of its windows the profile knows belong on the same desktop, and any other window it
    /// has is there already. An app whose windows belong on several desktops stays.
    /// - Parameters:
    ///   - windows: Every window within reach, with the desktop it is on now.
    ///   - homes: The desktop each window of the profile belongs on, by ticket.
    /// - Returns: The journeys, the windows that are on another desktop than they belong and
    ///   stay there, and which of those stay for nothing but the other windows of their app.
    public static func journeys(of windows: [OpenWindow], to homes: [Int: String],
                                among desktops: [Desktop]) -> (journeys: [Journey], strays: Set<Int>, bound: Set<Int>) {
        let places = Dictionary(desktops.map { ($0.name, $0.display) }, uniquingKeysWith: { first, _ in first })
        var journeys: [Journey] = [], strays = Set<Int>(), bound = Set<Int>(), seen = Set<String>()
        for app in windows.map(\.app) where seen.insert(app).inserted {
            let own = windows.filter { $0.app == app }
            // A window that shows on every desktop is nowhere else than it belongs.
            let lost = own.filter { window in homes[window.ticket].map { window.desktop != nil && window.desktop != $0 } ?? false }
            guard let home = lost.first.flatMap({ homes[$0.ticket] }) else { continue }
            let isWhole = own.allSatisfy { window in homes[window.ticket].map { $0 == home } ?? (window.desktop == nil || window.desktop == home) }
            // Desktops that are gone lead nowhere, and one that has moved to another display
            // since would take the windows off the display they were just placed on.
            let isNear = places[home] != nil && lost.allSatisfy { $0.desktop.flatMap { places[$0] } == places[home] }
            if isWhole, isNear {
                journeys.append(Journey(app: app, desktop: home, tickets: lost.map(\.ticket)))
            } else {
                strays.formUnion(lost.map(\.ticket))
                if isNear { bound.formUnion(lost.map(\.ticket)) }
            }
        }
        return (journeys, strays, bound)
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
    /// title is the same, then the ones whose title begins alike, then whatever is left. Among
    /// equals the shortest way wins: a window that is where it belongs stays there, whatever it
    /// is called by now. A window is used once.
    /// - Returns: For each placement, the place in `windows` of its window, or nil if none is left.
    public static func match(_ placements: [Placement], to windows: [OpenWindow], in setup: Setup) -> [Int?] {
        var result = [Int?](repeating: nil, count: placements.count), free = Set(windows.indices)
        let targets = placements.map { frame(for: $0, in: setup) }
        func way(from window: OpenWindow, to index: Int) -> CGFloat {
            guard let target = targets[index] else { return 0 }
            let isElsewhere = placements[index].desktop.map { home in window.desktop.map { $0 != home } ?? false } ?? false
            // Another desktop is farther away than any place on this one.
            return hypot(window.frame.midX - target.midX, window.frame.midY - target.midY) + abs(window.frame.width - target.width)
                + abs(window.frame.height - target.height) + (isElsewhere ? 1_000_000 : 0)
        }
        func assign(where isMatch: (Placement, OpenWindow) -> Bool) {
            var pairs: [(way: CGFloat, placement: Int, window: Int)] = []
            for index in placements.indices where result[index] == nil {
                for window in free where isMatch(placements[index], windows[window]) { pairs.append((way(from: windows[window], to: index), index, window)) }
            }
            for pair in pairs.sorted(by: { ($0.way, $0.placement, $0.window) < ($1.way, $1.placement, $1.window) })
            where result[pair.placement] == nil && free.contains(pair.window) {
                result[pair.placement] = pair.window
                free.remove(pair.window)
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

    /// Where the icon of a window can be seen among others: as near to the middle of the window
    /// as nothing in front covers it. Nil if there is no such place.
    public static func spot(for side: CGFloat, in window: CGRect, behind front: [CGRect]) -> CGPoint? {
        guard window.width >= side, window.height >= side else { return nil }
        func isClear(_ spot: CGPoint) -> Bool {
            let icon = CGRect(x: spot.x - side / 2, y: spot.y - side / 2, width: side, height: side)
            return !front.contains { $0.intersects(icon) }
        }
        let middle = CGPoint(x: window.midX, y: window.midY), rows = Int((window.height - side) / (side / 2)), columns = Int((window.width - side) / (side / 2))
        if isClear(middle) { return middle }
        var best: (spot: CGPoint, way: CGFloat)?
        for row in 0...rows {
            for column in 0...columns {
                // From edge to edge, so that a narrow strip that is left counts too.
                let spot = CGPoint(x: window.minX + side / 2 + (window.width - side) * (columns > 0 ? CGFloat(column) / CGFloat(columns) : 0.5),
                                   y: window.minY + side / 2 + (window.height - side) * (rows > 0 ? CGFloat(row) / CGFloat(rows) : 0.5))
                let way = hypot(spot.x - middle.x, spot.y - middle.y)
                if way < best?.way ?? .infinity, isClear(spot) { best = (spot, way) }
            }
        }
        return best?.spot
    }

    /// The same share of another display: for a window that hops from one to the next.
    public static func hop(_ window: CGRect, from: Desk, to: Desk) -> CGRect {
        guard from.visible.width > 0, from.visible.height > 0 else { return to.visible }
        let share = CGRect(x: (window.minX - from.visible.minX) / from.visible.width, y: (window.minY - from.visible.minY) / from.visible.height,
                           width: window.width / from.visible.width, height: window.height / from.visible.height)
        return place(share, in: to.visible)
    }
}
