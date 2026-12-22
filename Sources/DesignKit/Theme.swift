import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Design tokens. Layout, controls and the neutral colours follow the Claude iOS app (the dark
/// values are sampled from it). Signal colour and typeface are Forcequitter's own. Every text
/// colour clears WCAG AA on its background.
public enum Theme {
    public static let canvas = Color(dark: 0x181818, light: 0xFAF9F5)
    /// The frame around the canvas that holds the navigation: a shade behind it, so that the
    /// canvas reads as the page and the frame as its binding.
    public static let frame = Color(dark: 0x101010, light: 0xECEAE2)
    /// The search capsule.
    public static let surface = Color(dark: 0x1C1C1C, light: 0xFFFFFF)
    /// Round buttons inside the capsule.
    public static let control = Color(dark: 0x2F2F2F, light: 0xEFEDE5)
    /// Round buttons on the canvas.
    public static let chrome = Color(dark: 0x373737, light: 0xE8E6DD)
    /// Hovered and ticked rows, the active tab.
    public static let highlight = Color(dark: 0x2A2A2A, light: 0xEFEDE5)
    /// What stands raised on a track: the chosen word of a choice.
    public static let thumb = Color(dark: 0x4A4A4A, light: 0xFFFFFF)

    public static let primary = Color(dark: 0xF1F1F1, light: 0x1A1918)
    public static let secondary = Color(dark: 0xC2C2C2, light: 0x3D3D3A)
    public static let tertiary = Color(dark: 0x8E8E8E, light: 0x6F6E68)

    /// Signal purple as a fill, the same in both appearances; `onSignal` is the ink on top of it.
    /// Reserved for the mark, for what is ticked and for what just happened.
    public static let signal = Color(dark: 0x7B42BC, light: 0x7B42BC)
    public static let onSignal = Color(dark: 0xFFFFFF, light: 0xFFFFFF)
    /// The signal as text or line; lightened on the dark canvas, where the pure tone is too dim to read.
    public static let accent = Color(dark: 0xA873E8, light: 0x7B42BC)
    /// The one primary button, inverted against the canvas.
    public static let inverse = Color(dark: 0xEFEFEF, light: 0x1A1918)
    public static let onInverse = Color(dark: 0x1D1D1D, light: 0xFAF9F5)

    /// The ink of the menu bar, and the signal colour on it. The menu bar is light or dark with the
    /// wallpaper behind it, whatever the app looks like.
    public static func menuBarInk(isDark: Bool) -> Color { isDark ? .white : .black }
    public static func menuBarSignal(isDark: Bool) -> Color { isDark ? Color(red: 0.72, green: 0.52, blue: 0.96) : Color(red: 0.48, green: 0.26, blue: 0.74) }

    public static let hairline = Color(dark: 0xFFFFFF, light: 0x000000, opacity: 0.09)
    /// Rim light of the glass-like controls: bright top edge, faint flanks, a glint at the bottom.
    public static let rim = LinearGradient(
        stops: [
            .init(color: Color(dark: 0xFFFFFF, light: 0x000000, opacity: 0.30, lightOpacity: 0.12), location: 0),
            .init(color: Color(dark: 0xFFFFFF, light: 0x000000, opacity: 0.05, lightOpacity: 0.05), location: 0.5),
            .init(color: Color(dark: 0xFFFFFF, light: 0x000000, opacity: 0.20, lightOpacity: 0.09), location: 1),
        ],
        startPoint: .top, endPoint: .bottom
    )

    public static let panelSize = CGSize(width: 448, height: 640)
    public static let panelCorner: CGFloat = 26

    /// The voice of the app: a light, rounded sans. It ships with macOS, so no font file is bundled.
    public static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .light, design: .rounded)
    }
}

public extension Color {
    /// A colour that follows the system appearance.
    init(dark: UInt32, light: UInt32, opacity: Double = 1, lightOpacity: Double? = nil) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: isDark ? opacity : lightOpacity ?? opacity)
        })
    }
}

public extension String {
    /// The same text with each number held to the word after it, so that "220 MB" or "3 processes"
    /// never breaks between the two when a line wraps.
    var holdingUnits: String {
        replacingOccurrences(of: #"(?<=\d) (?=[A-Za-z%°µ])"#, with: "\u{00A0}", options: .regularExpression)
    }
}

/// Finder icons by path. The cache empties itself under memory pressure.
@MainActor
public enum Icons {
    private final class Entry {
        let icon: NSImage?

        init(_ icon: NSImage?) {
            self.icon = icon
        }
    }

    private static let cache = NSCache<NSString, Entry>()

    /// The icon of a file or bundle. Nil for a bare executable: all macOS has for one is a black
    /// tile that tells nothing and cannot be seen on a dark panel, see `sign(for:)`.
    static func icon(for path: String) -> NSImage? {
        if let entry = cache.object(forKey: path as NSString) { return entry.icon }
        // A link (Safari in /Applications, a tool in /opt/homebrew/bin) would wear the alias arrow:
        // the icon is the one of what it points to.
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let icon: NSImage? = switch (try? target.resourceValues(forKeys: [.contentTypeKey]))?.contentType {
        case UTType.unixExecutable: nil
        // What is no longer there, or was never seen, is drawn as the program it most likely was.
        case nil: target.pathExtension.isEmpty ? nil : NSWorkspace.shared.icon(for: .applicationBundle)
        default: NSWorkspace.shared.icon(forFile: target.path)
        }
        cache.setObject(Entry(icon), forKey: path as NSString)
        return icon
    }

    /// The symbol that stands for a bare executable: a tool somebody runs, or the machinery behind.
    static func sign(for path: String) -> String {
        ["/usr/bin/", "/bin/", "/usr/local/", "/opt/", "/Users/"].contains(where: path.hasPrefix) ? "terminal" : "gearshape"
    }

    public static func clear() {
        cache.removeAllObjects()
    }

    #if DEBUG
    /// Lets previews supply icons for programs that do not exist on disk.
    public static func seed(_ icon: NSImage, for path: String) {
        cache.setObject(Entry(icon), forKey: path as NSString)
    }
    #endif
}
