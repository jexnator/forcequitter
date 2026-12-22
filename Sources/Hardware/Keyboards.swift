import IOKit

/// The keyboards of this Mac and the way they are attached, as the registry of macOS lists them.
/// Reading it takes no permission and hears no key.
public enum Keyboards {
    struct Keyboard: Equatable {
        let transport: String
        let isBuiltIn: Bool
    }

    /// Whether a password could no longer be typed once Bluetooth is off. That is so on a Mac
    /// without a keyboard of its own while one is connected by Bluetooth. A second one on a cable
    /// does not count: security keys and headsets pass themselves off as keyboards, too.
    public static var needBluetooth: Bool { needBluetooth(connected()) }

    static func needBluetooth(_ keyboards: [Keyboard]) -> Bool {
        !keyboards.contains(where: \.isBuiltIn) && keyboards.contains { $0.transport.hasPrefix("Bluetooth") }
    }

    static func connected() -> [Keyboard] {
        var devices: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &devices) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(devices) }
        var keyboards: [Keyboard] = []
        while case let device = IOIteratorNext(devices), device != 0 {
            defer { IOObjectRelease(device) }
            func value(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            // The page of desktop controls, and on it what types.
            guard value("PrimaryUsagePage") as? Int == 1, value("PrimaryUsage") as? Int == 6 else { continue }
            keyboards.append(Keyboard(transport: value("Transport") as? String ?? "", isBuiltIn: value("Built-In") as? Bool == true))
        }
        return keyboards
    }
}
