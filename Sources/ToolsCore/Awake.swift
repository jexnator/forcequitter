import IOKit.pwr_mgt

/// Keeps the Mac from falling asleep by itself, the way a video player does: with a power
/// assertion. macOS lists it under the app's name, and drops it by itself should the app die.
@MainActor
public final class Awake {
    /// What macOS says about it to whoever asks why the Mac does not sleep.
    public nonisolated static let reason = "Forcequitter keeps this Mac awake"

    private var assertion: IOPMAssertionID = 0
    public private(set) var isHeld = false

    /// Closing the lid puts a Mac to sleep whatever any app asks for. One without a lid has no
    /// such switch.
    public nonisolated static let hasLid: Bool = {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0) != nil
    }()

    public init() {}

    /// - Parameter display: Also keeps the display from dimming and switching off.
    /// - Returns: False if macOS refused the assertion.
    @discardableResult
    public func hold(display: Bool) -> Bool {
        release()
        let kind = display ? kIOPMAssertPreventUserIdleDisplaySleep : kIOPMAssertPreventUserIdleSystemSleep
        isHeld = IOPMAssertionCreateWithName(kind as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), Self.reason as CFString, &assertion) == kIOReturnSuccess
        return isHeld
    }

    public func release() {
        guard isHeld else { return }
        IOPMAssertionRelease(assertion)
        isHeld = false
    }
}
