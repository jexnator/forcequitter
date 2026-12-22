import ApplicationServices

/// Finds out whether an app still answers. It is asked one small question over Accessibility:
/// an app whose main thread hangs lets it lapse, all others answer in a millisecond.
enum Hang {
    /// Seconds an app is given.
    private static let patience: Float = 0.4

    /// Which of the processes let the question lapse. Blocks for as long as they do. Without the
    /// Accessibility permission nobody can be asked, and nobody is accused.
    static func silent(among pids: [pid_t]) -> Set<pid_t> {
        guard AXIsProcessTrusted() else { return [] }
        return Set(pids.filter { pid in
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, patience)
            var answer: CFTypeRef?
            let asked = DispatchTime.now()
            // Whether it is in front, and never its role: Chromium takes a question for the role
            // as the sign of a screen reader and switches its support for one on.
            let error = AXUIElementCopyAttributeValue(app, kAXFrontmostAttribute as CFString, &answer)
            // An app that does not speak Accessibility fails the same way, but at once.
            return error == .cannotComplete && Float(DispatchTime.now().uptimeNanoseconds - asked.uptimeNanoseconds) / 1e9 >= patience * 0.9
        })
    }
}
