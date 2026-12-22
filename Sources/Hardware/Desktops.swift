import CoreGraphics
import Foundation

/// The desktops one swipes between, and the one way macOS leaves an ordinary app to bring windows
/// to another of them. No interface Apple describes knows desktops at all. Of the undescribed
/// ones, those that take a single window answer nobody but the Dock on macOS 27; the one that
/// ties a whole app to a desktop, as "Assign To" in the Dock does, answers everybody. Where a
/// function is gone there are no desktops to hand out, and whoever asks leaves windows on theirs.
public enum Desktops {
    /// An ordinary desktop; a full-screen window has one of its own, which is none of these.
    public struct Desktop: Equatable, Sendable {
        /// What the window server calls it until the next restart.
        public let number: UInt64
        /// What macOS calls it for good, however the desktops are reordered.
        public let name: String
        /// The display it belongs to.
        public let display: String
        public let isInFront: Bool
    }

    private typealias Connection = @convention(c) () -> Int32
    private typealias List = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Whereabouts = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias Assign = @convention(c) (Int32, pid_t, UInt64) -> Int32

    private static let image = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let connection = Dynamic.function("SLSMainConnectionID", in: image, as: Connection.self)
    private static let list = Dynamic.function("SLSCopyManagedDisplaySpaces", in: image, as: List.self)
    private static let whereabouts = Dynamic.function("SLSCopySpacesForWindows", in: image, as: Whereabouts.self)
    private static let assign = Dynamic.function("SLSProcessAssignToSpace", in: image, as: Assign.self)

    public static var isAvailable: Bool { connection != nil && list != nil && whereabouts != nil && assign != nil }

    /// Every ordinary desktop of every display. Empty where one of the functions is gone.
    public static func all() -> [Desktop] {
        guard isAvailable, let connection, let rows = list?(connection())?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return read(rows)
    }

    /// Desktops without a name are left out: they could not be found again.
    static func read(_ rows: [[String: Any]]) -> [Desktop] {
        rows.flatMap { row -> [Desktop] in
            let front = (row["Current Space"] as? [String: Any]).flatMap(number), display = row["Display Identifier"] as? String ?? ""
            return (row["Spaces"] as? [[String: Any]] ?? []).compactMap { space in
                guard (space["type"] as? NSNumber)?.intValue == 0, let number = number(of: space), let name = space["uuid"] as? String, !name.isEmpty else { return nil }
                return Desktop(number: number, name: name, display: display, isInFront: number == front)
            }
        }
    }

    private static func number(of space: [String: Any]) -> UInt64? {
        (space["ManagedSpaceID"] as? NSNumber)?.uint64Value
    }

    /// The desktops a window is on, by number: one as a rule, every one of a display for a
    /// window that shows everywhere, and that of a full-screen window as well.
    public static func numbers(of window: CGWindowID) -> [UInt64] {
        guard let connection, let whereabouts else { return [] }
        // 7: whatever kind of desktop it is, in front or not.
        return (whereabouts(connection(), 7, [NSNumber(value: window)] as CFArray)?.takeRetainedValue() as? [NSNumber] ?? []).map(\.uint64Value)
    }

    /// Brings every window of a program to a desktop, minimized ones and those on another
    /// display included. Windows that show on every desktop stay on every desktop.
    /// - Returns: Whether the window server took it. Where the windows are says more.
    @discardableResult
    public static func bring(_ program: pid_t, to desktop: Desktop) -> Bool {
        guard let connection, let assign else { return false }
        let isTaken = assign(connection(), program, desktop.number) == 0
        // The tie is loosened at once: what the program opens from now on belongs where the user is.
        _ = assign(connection(), program, 0)
        return isTaken
    }
}
