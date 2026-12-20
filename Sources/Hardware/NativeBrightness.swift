import CoreGraphics

/// The backlight of the displays macOS looks after itself: built-in panels and Apple's own
/// displays. macOS has no public way to ask where it stands or to move it, so this goes through
/// the framework System Settings uses, looked up by name. Every call says so if the function is
/// gone, and whoever asked falls back to leaving the display to macOS.
public enum NativeBrightness {
    private typealias Can = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Put = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let image = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    private static let can = Dynamic.function("DisplayServicesCanChangeBrightness", in: image, as: Can.self)
    private static let get = Dynamic.function("DisplayServicesGetBrightness", in: image, as: Get.self)
    private static let put = Dynamic.function("DisplayServicesSetBrightness", in: image, as: Put.self)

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
}
