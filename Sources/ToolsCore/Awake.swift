import IOKit.pwr_mgt

/// Keeps the Mac from falling asleep by itself, the way a video player does: with a power
/// assertion. macOS lists it under the app's name, and drops it by itself should the app die.
@MainActor
public final class Awake {
    private var assertion: IOPMAssertionID = 0
    public private(set) var isHeld = false

    public init() {}

    /// - Parameter display: Also keeps the display from dimming and switching off.
    /// - Returns: False if macOS refused the assertion.
    @discardableResult
    public func hold(display: Bool) -> Bool {
        release()
        let kind = display ? kIOPMAssertPreventUserIdleDisplaySleep : kIOPMAssertPreventUserIdleSystemSleep
        isHeld = IOPMAssertionCreateWithName(kind as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             "Forcequitter keeps this Mac awake" as CFString, &assertion) == kIOReturnSuccess
        return isHeld
    }

    public func release() {
        guard isHeld else { return }
        IOPMAssertionRelease(assertion)
        isHeld = false
    }
}
