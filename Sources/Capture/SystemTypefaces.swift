import AppKit
import CaptureCore

/// The typefaces the app writes with: the system's own designs, which have every weight, for
/// four of them, and families that ship with macOS for the two written by hand.
///
/// The designs are asked for through AppKit, the only public door to them. Should a design be
/// refused one day, the plain system font answers in its place.
struct SystemTypefaces: Typefaces {
    /// Makes these the typefaces everything is measured and drawn with. Once is enough.
    static let install: Void = { Lettering.typefaces = SystemTypefaces() }()

    func cut(_ style: Style, size: CGFloat) -> (font: CTFont, isLeaned: Bool) {
        let design: NSFontDescriptor.SystemDesign
        switch style.face {
        case .hand, .marker: return NamedTypefaces().cut(style, size: size)
        case .sans: design = .default
        case .serif: design = .serif
        case .mono: design = .monospaced
        case .round: design = .rounded
        }
        let weight: NSFont.Weight = switch style.heft {
        case .light: .light
        case .regular: .regular
        case .bold: .bold
        }
        let system = NSFont.systemFont(ofSize: size, weight: weight).fontDescriptor, descriptor = system.withDesign(design) ?? system
        let upright = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        guard style.isItalic else { return (upright, false) }
        // With the bold trait kept: asking for slanted alone would give the regular weight back.
        let slanted = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.italic))
        if let font = NSFont(descriptor: slanted, size: size), font.fontDescriptor.symbolicTraits.contains(.italic) { return (font, false) }
        return (upright, true)
    }
}
