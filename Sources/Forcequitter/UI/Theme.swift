import AppKit
import SwiftUI

/// Design tokens. Layout, controls and the neutral colours follow the Claude iOS app (the dark
/// values are sampled from it). Signal colour and typeface are Forcequitter's own. Every text
/// colour clears WCAG AA on its background.
enum Theme {
    static let canvas = Color(dark: 0x181818, light: 0xFAF9F5)
    /// The search capsule.
    static let surface = Color(dark: 0x1C1C1C, light: 0xFFFFFF)
    /// Round buttons inside the capsule.
    static let control = Color(dark: 0x2F2F2F, light: 0xEFEDE5)
    /// Round buttons on the canvas.
    static let chrome = Color(dark: 0x373737, light: 0xE8E6DD)
    /// Hovered and ticked rows, the active tab.
    static let highlight = Color(dark: 0x2A2A2A, light: 0xEFEDE5)

    static let primary = Color(dark: 0xF1F1F1, light: 0x1A1918)
    static let secondary = Color(dark: 0xC2C2C2, light: 0x3D3D3A)
    static let tertiary = Color(dark: 0x8E8E8E, light: 0x6F6E68)

    /// Signal purple as a fill, the same in both appearances; `onSignal` is the ink on top of it.
    /// Reserved for the mark, for what is ticked and for what just happened.
    static let signal = Color(dark: 0x7B42BC, light: 0x7B42BC)
    static let onSignal = Color(dark: 0xFFFFFF, light: 0xFFFFFF)
    /// The signal as text or line; lightened on the dark canvas, where the pure tone is too dim to read.
    static let accent = Color(dark: 0xA873E8, light: 0x7B42BC)
    /// The one primary button, inverted against the canvas.
    static let inverse = Color(dark: 0xEFEFEF, light: 0x1A1918)
    static let onInverse = Color(dark: 0x1D1D1D, light: 0xFAF9F5)

    static let hairline = Color(dark: 0xFFFFFF, light: 0x000000, opacity: 0.09)
    /// Rim light of the glass-like controls: bright top edge, faint flanks, a glint at the bottom.
    static let rim = LinearGradient(
        stops: [
            .init(color: Color(dark: 0xFFFFFF, light: 0x000000, opacity: 0.30, lightOpacity: 0.12), location: 0),
            .init(color: Color(dark: 0xFFFFFF, light: 0x000000, opacity: 0.05, lightOpacity: 0.05), location: 0.5),
            .init(color: Color(dark: 0xFFFFFF, light: 0x000000, opacity: 0.20, lightOpacity: 0.09), location: 1),
        ],
        startPoint: .top, endPoint: .bottom
    )

    static let panelSize = CGSize(width: 380, height: 640)
    static let panelCorner: CGFloat = 26

    /// The voice of the app: a light, rounded sans. It ships with macOS, so no font file is bundled.
    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .light, design: .rounded)
    }
}

extension Color {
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

/// Finder icons by path. The cache empties itself under memory pressure.
@MainActor
enum Icons {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(for path: String) -> NSImage {
        if let icon = cache.object(forKey: path as NSString) { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }

    static func clear() {
        cache.removeAllObjects()
    }

    #if DEBUG
    /// Lets previews supply icons for programs that do not exist on disk.
    static func seed(_ icon: NSImage, for path: String) {
        cache.setObject(icon, forKey: path as NSString)
    }
    #endif
}
