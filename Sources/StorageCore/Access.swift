import Darwin
import Foundation

/// What macOS lets this app read of the disk.
public enum Access {
    /// The lists of permissions macOS keeps, the user's and the Mac's. Only an app with Full
    /// Disk Access may open them; an account that never answered a question has just the second.
    static var lists: [String] {
        [FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/com.apple.TCC/TCC.db").path,
         "/Library/Application Support/com.apple.TCC/TCC.db"]
    }

    /// Whether Full Disk Access is on. No call of macOS says so; a file only such an app may
    /// open does. Trying brings up no question, and puts the app on the list where the switch is.
    public static func isWholeDiskOpen() -> Bool {
        canOpen(anyOf: lists)
    }

    static func canOpen(anyOf paths: [String]) -> Bool {
        paths.contains { path in
            let file = open(path, O_RDONLY)
            guard file >= 0 else { return false }
            close(file)
            return true
        }
    }
}
