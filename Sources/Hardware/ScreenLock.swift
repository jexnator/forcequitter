import Darwin

/// Locks the screen at once, the way the menu bar's own "Lock Screen" does. macOS has no public
/// call for it; this is the one its own login window uses.
public enum ScreenLock {
    private static let lockNow = Dynamic.function("SACLockScreenImmediate", in: "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login",
                                                  as: (@convention(c) () -> Int32).self)

    public static var isAvailable: Bool { lockNow != nil }

    /// False if this macOS no longer has the call. The caller then puts the display to sleep
    /// instead, which locks wherever a password is required right away.
    @discardableResult
    public static func lock() -> Bool {
        guard let lockNow else { return false }
        return lockNow() == 0
    }
}
