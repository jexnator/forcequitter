import Foundation

/// Rules that turn an executable path into the program it belongs to.
public enum Location {
    /// The folders people install apps into.
    public static let appFolders = ["/Applications", NSHomeDirectory() + "/Applications"]

    /// Bundle types that own every executable inside them. Frameworks are left out on purpose:
    /// they host unrelated daemons side by side.
    private static let bundleSuffixes = [".app", ".appex", ".xpc", ".systemextension", ".dext"]

    /// Locations sealed by System Integrity Protection, i.e. software that ships with macOS.
    private static let systemPrefixes = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"]

    /// Executables the login session cannot survive losing.
    private static let critical: Set<Substring> = ["launchd", "kernel_task", "WindowServer", "loginwindow"]

    /// The outermost bundle containing `path`, or `path` itself for a bare executable.
    public static func root(of path: String) -> String {
        var start = path.startIndex
        while let slash = path[start...].firstIndex(of: "/") {
            if isBundle(path[start..<slash]) { return String(path[..<slash]) }
            start = path.index(after: slash)
        }
        return path
    }

    public static func isBundle(_ path: some StringProtocol) -> Bool {
        bundleSuffixes.contains { path.hasSuffix($0) && path.count > $0.count }
    }

    /// System extensions and driver extensions are started and supervised by macOS itself.
    public static func isSystemExtension(_ path: String) -> Bool {
        let root = root(of: path)
        return root.hasSuffix(".systemextension") || root.hasSuffix(".dext")
    }

    public static func isSystem(_ path: String) -> Bool {
        systemPrefixes.contains { path.hasPrefix($0) } && !path.hasPrefix("/usr/local/")
    }

    /// Whether a bundle is an app somebody installed: in one of the folders for apps, or in one
    /// its maker put in there.
    public static func isInstalledApp(_ root: String, in folders: [String] = appFolders) -> Bool {
        root.hasSuffix(".app") && folders.contains { root.hasPrefix($0 + "/") && root.dropFirst($0.count + 1).split(separator: "/").count <= 2 }
    }

    /// A helper that ships with macOS and works for whoever asks for it.
    static func isService(_ root: String) -> Bool {
        isSystem(root) && (root.hasSuffix(".xpc") || root.hasSuffix(".appex"))
    }

    public static func isCritical(_ path: String) -> Bool {
        isSystem(path) && critical.contains(path[...].split(separator: "/").last ?? "")
    }

    /// Human-readable fallback name: the last path component without its bundle extension.
    public static func name(of root: String) -> String {
        let last = root.split(separator: "/").last.map(String.init) ?? root
        guard isBundle(last), let dot = last.lastIndex(of: ".") else { return last }
        return String(last[..<dot])
    }
}
