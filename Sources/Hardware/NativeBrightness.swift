import CoreGraphics

/// Tells whether macOS sets a display's backlight itself, as it does for built-in panels and for
/// Apple's own displays. Those keep their native keys and sliders; Forcequitter stays out of the way.
public enum NativeBrightness {
    private typealias Can = @convention(c) (CGDirectDisplayID) -> Bool

    private static let can = Dynamic.function("DisplayServicesCanChangeBrightness",
                                              in: "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", as: Can.self)

    public static func isAvailable(for display: CGDirectDisplayID) -> Bool {
        // Without the lookup, the built-in panel is the one display that is certain to be native.
        can?(display) ?? (CGDisplayIsBuiltin(display) != 0)
    }
}
