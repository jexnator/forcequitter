import CoreGraphics
import CoreText
import Foundation

/// Finds the font for a look of text.
///
/// The best typefaces on a Mac are the system's own designs, and those can only be asked for
/// through AppKit, which nothing in this target may link. So the search is a seam: this target
/// knows the families that are found by name, and whoever has AppKit hands over a better search.
public protocol Typefaces: Sendable {
    /// The font at a size in pixels, and whether its letters still have to be leaned over by
    /// whoever draws them: true where slanted text is asked of a typeface without a slanted cut.
    func cut(_ style: Style, size: CGFloat) -> (font: CTFont, isLeaned: Bool)
}

/// Typefaces by the names of families that ship with macOS, found through Core Text alone. A
/// family that has no cut for a weight answers with its nearest one, and a family that is
/// missing altogether becomes Core Text's fallback: there is always a font.
public struct NamedTypefaces: Typefaces {
    public init() {}

    public static func family(of face: Face) -> String {
        switch face {
        case .sans: "Helvetica Neue"
        case .serif: "Georgia"
        case .mono: "Menlo"
        case .round: "Arial Rounded MT Bold"
        case .hand: "Noteworthy"
        case .marker: "Marker Felt"
        }
    }

    public func cut(_ style: Style, size: CGFloat) -> (font: CTFont, isLeaned: Bool) {
        let weight: CGFloat = switch style.heft {
        case .light: -0.4
        case .regular: 0
        case .bold: 0.4
        }
        let attributes: [CFString: Any] = [kCTFontFamilyNameAttribute: Self.family(of: style.face), kCTFontTraitsAttribute: [kCTFontWeightTrait: weight]]
        let upright = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), size, nil)
        guard style.isItalic else { return (upright, false) }
        // The slanted cut of the same weight, if the family has one.
        if let slanted = CTFontCreateCopyWithSymbolicTraits(upright, size, nil, .traitItalic, .traitItalic) { return (slanted, false) }
        return (upright, true)
    }
}

/// Text on a capture, measured and drawn the same way.
public enum Lettering {
    /// How far letters are leaned over where a typeface has no slanted cut of its own.
    public static let lean: CGFloat = 0.2

    /// Where fonts come from. Families found by name until the part of the app that has AppKit
    /// hands over the search for the system's own designs, once, before it draws anything.
    public static var typefaces: any Typefaces {
        get { shelf.lock.withLock { shelf.typefaces } }
        set { shelf.lock.withLock { shelf.typefaces = newValue } }
    }

    private final class Shelf: @unchecked Sendable {
        let lock = NSLock()
        var typefaces: any Typefaces = NamedTypefaces()
    }

    private static let shelf = Shelf()

    /// The digits in a step badge: the system's own bold, whatever the text is set in.
    static func line(_ text: String, size: CGFloat) -> CTLine {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true]
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
    }

    /// The font a style asks for, at a size in pixels.
    public static func font(_ style: Style, size: CGFloat) -> CTFont {
        cut(style, size: size).font
    }

    /// The font, and whether its letters still have to be leaned over by whoever draws them.
    public static func cut(_ style: Style, size: CGFloat) -> (font: CTFont, isLeaned: Bool) {
        typefaces.cut(style, size: size)
    }

    /// Whether a face has a cut of its own for a weight, or only answers with a neighbour.
    public static func offers(_ heft: Heft, in face: Face) -> Bool {
        func cut(_ heft: Heft) -> String { CTFontCopyPostScriptName(font(Style(face: face, heft: heft), size: 12)) as String }
        return heft == .regular || cut(heft) != cut(.regular)
    }

    static func line(_ text: String, style: Style, scale: CGFloat) -> CTLine {
        let attributes: [CFString: Any] = [kCTFontAttributeName: font(style, size: style.textSize * scale), kCTForegroundColorFromContextAttributeName: true]
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
    }

    /// Lines of the text as they were typed; an empty one still takes its height.
    static func lines(of text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// From one baseline to the next, in pixels: what the font itself asks for, and never less
    /// than a third more than its size.
    public static func lineHeight(_ style: Style, scale: CGFloat) -> CGFloat {
        let size = style.textSize * scale, font = font(style, size: size)
        return ceil(max(size * 1.3, CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)))
    }

    /// How far under the top of a line its baseline lies, in pixels: the letters stand in the
    /// middle of the line's height.
    public static func baseline(_ style: Style, scale: CGFloat) -> CGFloat {
        let font = font(style, size: style.textSize * scale), ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        return ((lineHeight(style, scale: scale) - ascent - descent) / 2 + ascent).rounded()
    }

    /// Room on both sides of the words, in pixels, so that the rim around them is inside the frame.
    public static func inset(scale: CGFloat) -> CGFloat { 2 * scale }

    static func size(of text: String, style: Style, scale: CGFloat) -> CGSize {
        let lines = lines(of: text.isEmpty ? " " : text)
        let width = lines.map { CTLineGetBoundsWithOptions(line($0.isEmpty ? " " : $0, style: style, scale: scale), []).width }.max() ?? 0
        return CGSize(width: ceil(width) + inset(scale: scale) * 2, height: lineHeight(style, scale: scale) * CGFloat(lines.count))
    }
}
