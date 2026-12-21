import ApplicationServices
import Foundation

/// The windows an app has on desktops that are not in front. The accessibility interface lists
/// an app's windows of the desktop in front only, yet it answers for any window that is asked
/// for by the number its app counts it under. Two functions macOS ships without declaring them
/// lead there. Where one of them is gone there are no such windows to hand out, and whoever
/// asks goes on with the desktop in front.
public enum DesktopWindows {
    private typealias Create = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private typealias Number = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let image = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
    private static let create = Dynamic.function("_AXUIElementCreateWithRemoteToken", in: image, as: Create.self)
    private static let number = Dynamic.function("_AXUIElementGetWindow", in: image, as: Number.self)

    /// How many of an app's elements are asked for at most. Apps count their windows up from
    /// nought; one that has opened more than these since it started keeps its late ones to itself.
    public static let reach = 1000

    public static var isAvailable: Bool { create != nil && number != nil }

    /// The number the window server knows a window under. Nil for what is no window.
    public static func number(of window: AXUIElement) -> CGWindowID? {
        var id = CGWindowID(0)
        guard let number, number(window, &id) == .success, id != 0 else { return nil }
        return id
    }

    /// The ordinary windows of a program among those the window server lists for it, whatever
    /// desktop they are on, by their number there. The search ends as soon as all are found.
    /// - Parameter wanted: The numbers of the windows to find.
    public static func elements(of pid: pid_t, wanted: Set<CGWindowID>) -> [CGWindowID: AXUIElement] {
        guard let create, number != nil, !wanted.isEmpty else { return [:] }
        // An element is named by the program, a mark that says the name is one of Cocoa's, and
        // the number the program counts it under.
        var token = Data(count: 20)
        token.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: pid, toByteOffset: 0, as: pid_t.self)
            bytes.storeBytes(of: Int32(0x636F_636F), toByteOffset: 8, as: Int32.self)
        }
        var found: [CGWindowID: AXUIElement] = [:], silent = 0
        for index in 0..<UInt64(reach) where found.count < wanted.count {
            token.withUnsafeMutableBytes { $0.storeBytes(of: index, toByteOffset: 12, as: UInt64.self) }
            guard let element = create(token as CFData)?.takeRetainedValue() else { continue }
            var value: CFTypeRef?
            let answer = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value)
            // A program that does not answer at all is not asked a thousand times.
            silent = answer == .cannotComplete ? silent + 1 : 0
            if silent >= 8 { break }
            guard answer == .success, value as? String == kAXStandardWindowSubrole, let window = self.number(of: element), wanted.contains(window) else { continue }
            found[window] = element
        }
        return found
    }
}
