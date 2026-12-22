import CoreGraphics
import Darwin
import Foundation

/// Locks the screen at once, the way the menu bar's own "Lock Screen" does, and says when it is
/// open again. macOS has no public call for either; these are the ones its own login window uses.
public enum ScreenLock {
    private static let lockNow = Dynamic.function("SACLockScreenImmediate", in: "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login",
                                                  as: (@convention(c) () -> Int32).self)

    /// What macOS calls out to every app once somebody has unlocked the screen. No document names
    /// it: whoever listens has to do without should it ever stay silent.
    public static let unlocked = Notification.Name("com.apple.screenIsUnlocked")

    public static var isAvailable: Bool { lockNow != nil }

    public static var isLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// False if this macOS no longer has the call. The caller then puts the display to sleep
    /// instead, which locks wherever a password is required right away.
    @discardableResult
    public static func lock() -> Bool {
        guard let lockNow else { return false }
        return lockNow() == 0
    }
}
