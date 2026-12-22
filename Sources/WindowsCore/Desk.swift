import CoreGraphics
import Foundation

/// What a display says about itself: who built it, which model, and its serial number. The same
/// display is the same on any port and after any restart.
public struct DeskIdentity: Codable, Hashable, Sendable {
    public let vendor: UInt32
    public let model: UInt32
    public let serial: UInt32

    public init(vendor: UInt32, model: UInt32, serial: UInt32) {
        self.vendor = vendor
        self.model = model
        self.serial = serial
    }
}

/// A display as a place for windows. Everything is counted from the top left corner of the
/// main display, the way windows themselves are.
public struct Desk: Equatable, Sendable {
    public let identity: DeskIdentity
    public let name: String
    /// The whole display.
    public let frame: CGRect
    /// The part windows may use: without the menu bar and the Dock.
    public let visible: CGRect
    public let isMain: Bool

    public init(identity: DeskIdentity, name: String, frame: CGRect, visible: CGRect? = nil, isMain: Bool = false) {
        self.identity = identity
        self.name = name
        self.frame = frame
        self.visible = visible ?? frame
        self.isMain = isMain
    }
}

/// The displays that are connected right now, and how they stand to each other.
public struct Setup: Equatable, Sendable {
    /// The main display first, then from left to right and top to bottom.
    public let desks: [Desk]

    public init(_ desks: [Desk]) {
        self.desks = desks.sorted { lhs, rhs in
            lhs.isMain != rhs.isMain ? lhs.isMain : (lhs.frame.minX, lhs.frame.minY) < (rhs.frame.minX, rhs.frame.minY)
        }
    }

    /// Tells one desk arrangement from another: which displays, how large each is, and where it
    /// stands. A layout that was saved under one key is exact under that key and nowhere else.
    public var key: String {
        desks.map { desk in
            "\(desk.identity.vendor)-\(desk.identity.model)-\(desk.identity.serial)@\(Int(desk.frame.width))x\(Int(desk.frame.height))+\(Int(desk.frame.minX))+\(Int(desk.frame.minY))"
        }.joined(separator: "|")
    }

    /// What to call it: the names of the displays.
    public var title: String {
        desks.isEmpty ? "No display" : desks.map(\.name).joined(separator: " + ")
    }

    /// The display a rectangle is on: the one that holds most of it, or else the nearest.
    public func desk(for frame: CGRect) -> Desk? {
        let overlapping = desks.max { lhs, rhs in
            let left = lhs.frame.intersection(frame), right = rhs.frame.intersection(frame)
            return left.width * left.height < right.width * right.height
        }
        if let overlapping, overlapping.frame.intersects(frame) { return overlapping }
        return desks.min { lhs, rhs in Self.distance(lhs.frame, frame) < Self.distance(rhs.frame, frame) }
    }

    /// The next display in the order of the setup, round and round. Nil with a single display.
    public func desk(after desk: Desk, step: Int) -> Desk? {
        guard desks.count > 1, let index = desks.firstIndex(of: desk) else { return nil }
        return desks[((index + step) % desks.count + desks.count) % desks.count]
    }

    private static func distance(_ rect: CGRect, _ other: CGRect) -> CGFloat {
        hypot(rect.midX - other.midX, rect.midY - other.midY)
    }
}

/// One of the desktops one swipes between.
public struct Desktop: Equatable, Sendable {
    /// What macOS calls it. The desktops may be reordered by use and the Mac started again: the
    /// name stays.
    public let name: String
    /// The display it belongs to, by whatever tells one from another.
    public let display: String
    public let isInFront: Bool

    public init(name: String, display: String, isInFront: Bool) {
        self.name = name
        self.display = display
        self.isInFront = isInFront
    }
}

/// A window that can be reached right now.
public struct OpenWindow: Equatable, Identifiable, Sendable {
    /// Hands the window back to the system to move it. Stays the same for as long as the window lives.
    public let ticket: Int
    /// The app it belongs to, by the name macOS knows it under.
    public let app: String
    public let appName: String
    /// Where the app is, for its icon.
    public let appPath: String
    public var title: String
    public var frame: CGRect
    public var isMinimized: Bool
    /// It is on a desktop that is not in front.
    public var isAway: Bool
    /// The name of its desktop, told on a look everywhere. Nil for a window that shows on every
    /// desktop, and where macOS does not say.
    public var desktop: String?

    public var id: Int { ticket }

    public init(ticket: Int, app: String, appName: String, appPath: String = "", title: String = "", frame: CGRect, isMinimized: Bool = false,
                isAway: Bool = false, desktop: String? = nil) {
        self.ticket = ticket
        self.app = app
        self.appName = appName
        self.appPath = appPath
        self.title = title
        self.frame = frame
        self.isMinimized = isMinimized
        self.isAway = isAway
        self.desktop = desktop
    }
}

/// What somebody wants to hear about.
public enum Attention: Sendable {
    /// Another desktop comes to the front, an app starts or ends, a display comes or goes: what
    /// can be reached has changed then.
    case reach
    /// A display comes or goes.
    case displays
    /// Somebody is back at the Mac: the displays wake up, or the screen is unlocked.
    case arrival
}

/// The windows and displays of this Mac. A seam, so that everything above it can be tested
/// without moving a real window.
public protocol WindowSystem: Sendable {
    /// Whether macOS lets this app move the windows of other apps.
    var isAllowed: Bool { get }
    /// Brings up the question, or the page of System Settings where the answer is given.
    func askForAccess()
    @MainActor func setup() -> Setup
    /// Whether the windows of desktops that are not in front can be reached on this Mac. Where
    /// they cannot, a profile holds and places one desktop at a time.
    var reachesEveryDesktop: Bool { get }
    /// The windows of the other apps that can be reached right now, from the front to the back.
    /// - Parameter everywhere: Those of the desktops that are not in front as well, after the
    ///   others and marked as away. Without it only the desktop in front is looked at, which
    ///   is quicker.
    func windows(everywhere: Bool) -> [OpenWindow]
    /// The window the user is working in.
    func front() -> OpenWindow?
    @discardableResult func move(_ ticket: Int, to frame: CGRect) -> Bool
    @discardableResult func setMinimized(_ isMinimized: Bool, _ ticket: Int) -> Bool
    func raise(_ ticket: Int)
    /// Whether an app can be brought to another desktop on this Mac. Where it cannot, windows
    /// are placed on the desktop they are on.
    var bringsApps: Bool { get }
    /// The desktops of every display. Empty where no app can be brought to another one.
    func desktops() -> [Desktop]
    /// The name of the desktop a window is on at this moment.
    func desktop(of ticket: Int) -> String?
    /// Brings the app a window belongs to to a desktop, with all of its windows: macOS does not
    /// hand them over one by one. False if the app has to stay: the user tied it to a desktop
    /// in the Dock, or one of its windows is full screen.
    @discardableResult func bring(appOf ticket: Int, to desktop: String) -> Bool
    func isRunning(_ app: String) -> Bool
    /// Where an app is on this Mac, for its icon. Nil if it is not.
    func path(of app: String) -> String?
    /// Starts an app without bringing it to the front. False if there is no such app on this Mac.
    func open(_ app: String) async -> Bool
    /// Whether somebody can be at the Mac: the displays are on, and the screen is not locked.
    /// Behind the lock screen macOS hands out no window.
    var isAttended: Bool { get }
    /// Says when something happens. macOS reports it; nothing is polled. Returns what ends it.
    func watch(_ what: Attention, _ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void
}
