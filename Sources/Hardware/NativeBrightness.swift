import CoreGraphics
import Foundation

/// The backlight of the displays macOS looks after itself: built-in panels and Apple's own
/// displays. macOS has no public way to ask where it stands or to move it, so this goes through
/// the framework System Settings uses, looked up by name. Every call says so if the function is
/// gone, and whoever asked falls back to leaving the display to macOS.
public enum NativeBrightness {
    private typealias Can = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Put = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias Listen = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback) -> Int32
    private typealias Leave = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?) -> Int32

    private static let image = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    private static let can = Dynamic.function("DisplayServicesCanChangeBrightness", in: image, as: Can.self)
    private static let get = Dynamic.function("DisplayServicesGetBrightness", in: image, as: Get.self)
    private static let put = Dynamic.function("DisplayServicesSetBrightness", in: image, as: Put.self)
    private static let listen = Dynamic.function("DisplayServicesRegisterForBrightnessChangeNotifications", in: image, as: Listen.self)
    private static let leave = Dynamic.function("DisplayServicesUnregisterForBrightnessChangeNotifications", in: image, as: Leave.self)

    /// Whether macOS sets this display's backlight itself.
    public static func isAvailable(for display: CGDirectDisplayID) -> Bool {
        // Without the lookup, the built-in panel is the one display that is certain to be native.
        can?(display) ?? (CGDisplayIsBuiltin(display) != 0)
    }

    /// Where the backlight stands between 0 and 1. Nil if macOS does not say.
    public static func level(of display: CGDirectDisplayID) -> Double? {
        var value: Float = 0
        guard let get, get(display, &value) == 0, value.isFinite else { return nil }
        return Double(min(max(value, 0), 1))
    }

    /// Moves the backlight to a place between 0 and 1. False if macOS did not take it.
    @discardableResult
    public static func set(_ level: Double, of display: CGDirectDisplayID) -> Bool {
        guard let put, level.isFinite else { return false }
        return put(display, Float(min(max(level, 0), 1))) == 0
    }

    /// Whether macOS tells when a backlight moves.
    public static let canWatch = listen != nil && leave != nil

    /// Calls back with the new place whenever the backlight moves, whoever moved it: a key,
    /// Control Center, the light in the room, or this app. macOS tells by itself, on a thread of
    /// its own; nothing is polled. Returns the way to stop, or nil if macOS does not tell.
    public static func watch(_ display: CGDirectDisplayID, _ onChange: @escaping @Sendable (Double) -> Void) -> (@Sendable () -> Void)? {
        guard let listen, let leave else { return nil }
        let number = watchers.add(onChange)
        // The function hands back what it was given as the observer. A number and not an address,
        // so that a notice that arrives late finds nothing instead of something that is gone.
        guard listen(display, UnsafeRawPointer(bitPattern: number), { _, observer, _, _, info in
            guard let observer, let value = (info as NSDictionary?)?["value"] as? Double, value.isFinite else { return }
            NativeBrightness.watchers.tell(UInt(bitPattern: observer), min(max(value, 0), 1))
        }) == 0 else {
            watchers.remove(number)
            return nil
        }
        return {
            watchers.remove(number)
            _ = leave(display, UnsafeRawPointer(bitPattern: number))
        }
    }

    private static let watchers = Watchers()

    /// Who wants to know, by number.
    private final class Watchers: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [UInt: @Sendable (Double) -> Void] = [:]
        private var last: UInt = 0

        func add(_ work: @escaping @Sendable (Double) -> Void) -> UInt {
            lock.withLock {
                last += 1
                all[last] = work
                return last
            }
        }

        func remove(_ number: UInt) {
            lock.withLock { all[number] = nil }
        }

        func tell(_ number: UInt, _ level: Double) {
            lock.withLock { all[number] }?(level)
        }
    }
}
