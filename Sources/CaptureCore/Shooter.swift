import CoreGraphics
import Foundation
import ScreenCaptureKit

/// A window that can be captured, as the picker shows it.
public struct WindowInfo: Identifiable, Equatable, Sendable {
    public let id: CGWindowID
    /// Where it is, in the global coordinates of the displays: points, origin at the top left of
    /// the main display.
    public let frame: CGRect
    public let title: String
    public let app: String

    public init(id: CGWindowID, frame: CGRect, title: String, app: String) {
        self.id = id
        self.frame = frame
        self.title = title
        self.app = app
    }
}

/// What to take a picture of.
public enum Target: Equatable, Sendable {
    /// A whole display.
    case display(CGDirectDisplayID)
    /// Part of a display. The rectangle is in global coordinates, like a window's frame.
    case area(CGRect, on: CGDirectDisplayID)
    /// One window on its own, with its shadow and nothing behind it.
    case window(CGWindowID)
}

/// A picture of the screen together with how many pixels it has per point.
public struct Shot: @unchecked Sendable {
    public let image: CGImage
    public let scale: CGFloat

    public init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
    }
}

/// Takes pictures of the screen.
public protocol Shooting: Sendable {
    /// Whether macOS lets this app record the screen.
    var isAllowed: Bool { get }
    /// Asks macOS for it, which shows the system's own dialog once.
    func askForAccess()
    /// The windows on screen, front to back, without this app's own.
    func windows() async -> [WindowInfo]
    func capture(_ target: Target) async -> Shot?
}

/// The real thing: ScreenCaptureKit, the interface macOS offers for exactly this.
public struct ScreenShooter: Shooting {
    public init() {}

    public var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    public func askForAccess() {
        CGRequestScreenCaptureAccess()
    }

    public func windows() async -> [WindowInfo] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return [] }
        let own = ProcessInfo.processInfo.processIdentifier
        return content.windows.compactMap { window in
            // Layer zero is where ordinary windows live; menus, the Dock and overlays sit above.
            guard window.windowLayer == 0, window.isOnScreen, window.frame.width >= 40, window.frame.height >= 40,
                  let app = window.owningApplication, app.processID != own else { return nil }
            return WindowInfo(id: window.windowID, frame: window.frame, title: window.title ?? "", app: app.applicationName)
        }
    }

    public func capture(_ target: Target) async -> Shot? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let filter: SCContentFilter, configuration = SCStreamConfiguration()
        configuration.showsCursor = false
        configuration.captureResolution = .best
        switch target {
        case .display(let id), .area(_, let id):
            guard let display = content.displays.first(where: { $0.displayID == id }) else { return nil }
            // The panel and the selection overlay are this app's own windows and stay out of the picture.
            let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            var size = display.frame.size
            if case .area(let rect, _) = target {
                let area = rect.standardized.intersection(display.frame)
                guard area.width >= 1, area.height >= 1 else { return nil }
                // The source rectangle counts from the display's own top left corner.
                configuration.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
                size = area.size
            }
            let scale = CGFloat(filter.pointPixelScale)
            configuration.width = Int((size.width * scale).rounded())
            configuration.height = Int((size.height * scale).rounded())
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else { return nil }
            filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            configuration.width = Int((filter.contentRect.width * scale).rounded())
            configuration.height = Int((filter.contentRect.height * scale).rounded())
            configuration.ignoreShadowsSingleWindow = false
        }
        guard configuration.width > 0, configuration.height > 0,
              let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { return nil }
        return Shot(image: image, scale: CGFloat(filter.pointPixelScale))
    }
}
