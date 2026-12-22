import AppKit
import ApplicationServices

/// Permissions that macOS only hands out by the user's own hand in System Settings. A module asks
/// when the user switches on what needs one, never before, and works without it as far as it can.
public enum Permission: Sendable {
    /// Control over input events: taking over keys, locking the keyboard.
    case accessibility

    public var isGranted: Bool {
        AXIsProcessTrusted()
    }

    /// Shows the system's own explanation and puts the app on the list in System Settings.
    public func request() {
        // The documented name of `kAXTrustedCheckOptionPrompt`, spelled out because the constant is not concurrency-safe.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
}

/// The app in which macOS keeps its settings.
public enum SystemSettings {
    /// - Parameter page: What macOS calls the page, e.g. "com.apple.preference.security?Privacy_AllFiles".
    @MainActor public static func open(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:" + page) { NSWorkspace.shared.open(url) }
    }
}
