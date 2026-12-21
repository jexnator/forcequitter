import CoreGraphics
import CoreText
import Foundation

/// Bakes annotations into a capture and dresses the result up. Plain Core Graphics, so what is
/// saved is exactly what was drawn, on any Mac.
public enum Composer {
    private static let paper = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    /// - Parameters:
    ///   - scale: Pixels per point of the capture: 2 for a Retina screen.
    ///   - dressing: Padding, round corners and a shadow around the picture; nil leaves it bare.
    public static func render(_ image: CGImage, annotations: [Annotation], scale: CGFloat = 2, dressing: Dressing? = nil) -> CGImage? {
        guard let marked = mark(image, annotations: annotations, scale: scale) else { return nil }
        return dressing.map { dress(marked, with: $0, scale: scale) } ?? marked
    }

    /// A part of the picture, as a picture of its own.
    public static func crop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard area.width >= 1, area.height >= 1 else { return nil }
        return image.cropping(to: area)
    }

    private static func context(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, width <= 32_768, height <= 32_768 else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func mark(_ image: CGImage, annotations: [Annotation], scale: CGFloat) -> CGImage? {
        guard let context = context(width: image.width, height: image.height) else { return nil }
        let height = CGFloat(image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // Redactions come first and work on the pixels themselves, so nothing drawn later can
        // be peeled off to get at what was underneath.
        for case .redaction(let rect) in annotations.map(\.kind) { redact(rect.standardized, of: image, in: context) }
        // From here on the origin is at the top left, like the coordinates of the annotations.
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        // The text marker first: an arrow or a frame that crosses a highlight keeps its own colour.
        for annotation in annotations.filter(\.isHighlight) + annotations.filter({ !$0.isHighlight }) {
            let style = annotation.style, ink = style.ink.color
            context.setStrokeColor(ink)
            context.setFillColor(ink)
            context.setLineWidth(style.width * scale)
            switch annotation.kind {
            case .redaction:
                break
            case .highlight(let rect):
                // Laid over, not multiplied in: on a dark screen a marker that only darkens
                // would not show. Its colour at a part of its strength tints light and dark alike.
                let box = rect.standardized, corner = min(3 * scale, box.width / 2, box.height / 2)
                context.setFillColor(ink.copy(alpha: Annotation.highlightStrength) ?? ink)
                context.addPath(CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil))
                context.fillPath()
            default:
                lift(annotation, scale: scale, in: context) { paint(annotation, scale: scale, in: context) }
            }
        }
        return context.makeImage()
    }

    /// Draws a mark with a soft shadow under it, the way a sticker lifts off a page. The shadow
    /// sets it off from whatever it lies on, a light mark from a light ground as much as a red
    /// one from red, so that nothing needs a rim in another colour to show.
    private static func lift(_ annotation: Annotation, scale: CGFloat, in context: CGContext, draw: () -> Void) {
        let width = annotation.style.width * scale
        // Softer under a thick line than under a thin one, and tight under words, which a wide
        // shadow would blur.
        let blur = if case .text = annotation.kind { 1.25 * scale } else { 2 * scale + width * 0.3 }
        // As far as anything reaches past its frame: half a line, the head of an arrow, the shadow.
        let reach = width * 3 + 8 * scale + blur * 2
        context.saveGState()
        // The offset is counted in the bitmap's own space, where down is negative.
        context.setShadow(offset: CGSize(width: 0, height: -scale), blur: blur, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.4))
        // One layer for the whole mark: its parts cast one shadow, and none onto each other.
        context.beginTransparencyLayer(in: annotation.frame(scale: scale).insetBy(dx: -reach, dy: -reach), auxiliaryInfo: nil)
        draw()
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private static func paint(_ annotation: Annotation, scale: CGFloat, in context: CGContext) {
        let style = annotation.style
        switch annotation.kind {
        case .redaction, .highlight:
            break
        case .box(let rect):
            // Rounder as the line gets thicker, and never rounder than a small frame allows.
            let box = rect.standardized, corner = min((style.width + 3) * scale, box.width / 2, box.height / 2)
            context.addPath(CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil))
            context.strokePath()
        case .ellipse(let rect):
            context.strokeEllipse(in: rect.standardized)
        case .line(let from, let to):
            context.move(to: from)
            context.addLine(to: to)
            context.strokePath()
        case .arrow(let from, let to):
            arrow(from: from, to: to, style: style, scale: scale, in: context)
        case .step(let center, let number):
            let radius = style.badgeRadius * scale
            context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            // Centred on what is drawn of the digits and not on the room their font keeps for
            // them: a 1 stands in the middle of the disc like an 8 does.
            let line = Lettering.line(String(number), size: radius * 1.15), drawn = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
            draw(line, at: CGPoint(x: center.x - drawn.midX, y: center.y + drawn.midY), color: style.ink.contrast, in: context)
        case .text(let origin, let text):
            write(text, at: origin, style: style, scale: scale, in: context)
        }
    }

    /// Sets words on the picture, with the lines under and through them where asked for.
    private static func write(_ text: String, at origin: CGPoint, style: Style, scale: CGFloat, in context: CGContext) {
        let size = style.textSize * scale, (font, isLeaned) = Lettering.cut(style, size: size)
        let lineHeight = Lettering.lineHeight(style, scale: scale), drop = Lettering.baseline(style, scale: scale)
        // Upright in a context whose y axis points down, and leaned over where the typeface cannot do it itself.
        let upright = CGAffineTransform(a: 1, b: 0, c: isLeaned ? Lettering.lean : 0, d: -1, tx: 0, ty: 0)
        // The lines sit where the font says they belong, and are as thick as it draws them.
        let rule = max(CTFontGetUnderlineThickness(font), scale / 2), under = -CTFontGetUnderlinePosition(font), through = -CTFontGetXHeight(font) / 2
        for (index, words) in Lettering.lines(of: text).enumerated() where !words.isEmpty {
            let line = Lettering.line(words, style: style, scale: scale), width = CTLineGetBoundsWithOptions(line, []).width
            let baseline = CGPoint(x: origin.x + Lettering.inset(scale: scale), y: origin.y + lineHeight * CGFloat(index) + drop)
            draw(line, at: baseline, color: style.ink.color, matrix: upright, in: context)
            for offset in (style.isUnderlined ? [under] : []) + (style.isStruck ? [through] : []) {
                context.fill(CGRect(x: baseline.x, y: baseline.y + offset - rule / 2, width: width, height: rule))
            }
        }
    }

    /// Draws text upright in a context whose y axis points down.
    private static func draw(_ line: CTLine, at baseline: CGPoint, color: CGColor, matrix: CGAffineTransform = CGAffineTransform(scaleX: 1, y: -1),
                             in context: CGContext) {
        context.saveGState()
        context.setTextDrawingMode(.fill)
        context.setFillColor(color)
        context.textMatrix = matrix
        context.textPosition = baseline
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// An arrow as plain as a line: a shaft of one thickness from its round tail to its head,
    /// and a head whose back is cut in a little, which makes it a head and not a triangle.
    private static func arrow(from: CGPoint, to: CGPoint, style: Style, scale: CGFloat, in context: CGContext) {
        let width = style.width * scale, length = hypot(to.x - from.x, to.y - from.y)
        guard length > 1 else { return }
        let along = CGPoint(x: (to.x - from.x) / length, y: (to.y - from.y) / length), across = CGPoint(x: -along.y, y: along.x)
        func point(_ distance: CGFloat, _ offset: CGFloat) -> CGPoint {
            CGPoint(x: from.x + along.x * distance + across.x * offset, y: from.y + along.y * distance + across.y * offset)
        }
        // The head grows with the line. An arrow too short for a shaft is its head alone.
        let whole = width * 3 + 8 * scale, hasShaft = length > whole * 1.25
        let head = hasShaft ? whole : length, wing = head * 0.46, notch = head * 0.22
        if hasShaft {
            // The shaft ends inside the head, where its round end does not show.
            context.move(to: from)
            context.addLine(to: point(length - head + notch + width / 2, 0))
            context.strokePath()
        }
        // A hair of outline in the ink rounds the corners of the head. The tip is set back by
        // what the outline adds, so that the arrow ends where it points to.
        let soft = min(width * 0.5, head * 0.12)
        let dart = CGMutablePath()
        dart.move(to: point(length - soft / 2, 0))
        dart.addLine(to: point(length - head, -wing))
        dart.addLine(to: point(length - head + notch, 0))
        dart.addLine(to: point(length - head, wing))
        dart.closeSubpath()
        context.setLineWidth(soft)
        context.addPath(dart)
        context.drawPath(using: .fillStroke)
    }

    /// The colour to start drawing with on a picture: the app's own wherever it shows, and
    /// otherwise the one at hand that shows on most of the picture. A screenshot can be light,
    /// dark or anything between, and a mark is there to be seen.
    public static func startingInk(for image: CGImage) -> Ink {
        // A coarse copy says what a picture is made of.
        let side = 24
        guard let context = context(width: side, height: side) else { return .violet }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return .violet }
        let grounds = (0..<side * side).map { index -> Double in
            let pixel = bytes + (index / side) * context.bytesPerRow + (index % side) * 4
            return Ink(red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[2]) / 255).luminance
        }
        /// The part of the picture a colour shows on clearly.
        func reach(_ ink: Ink) -> Int { grounds.count { Ink.contrast(ink.luminance, $0) >= 3 } }
        if reach(.violet) * 5 >= grounds.count * 3 { return .violet }
        // Of those that reach as far, the one that comes first among the colours at hand.
        let inks = Ink.presets.map(\.ink), best = inks.map(reach).max() ?? 0
        return inks.first { reach($0) == best } ?? .violet
    }

    /// The colour of one pixel of the picture, counted from its top left corner.
    public static func ink(of image: CGImage, at point: CGPoint) -> Ink? {
        let spot = CGRect(x: point.x.rounded(.down), y: point.y.rounded(.down), width: 1, height: 1)
        guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(spot), let pixel = image.cropping(to: spot),
              let context = context(width: 1, height: 1) else { return nil }
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return Ink(red: Double(bytes[0]) / 255, green: Double(bytes[1]) / 255, blue: Double(bytes[2]) / 255)
    }

    /// Replaces an area by a coarse mosaic of itself: shrunk to a few blocks and blown up again
    /// without smoothing. What was written there cannot be read back out of it.
    private static func redact(_ rect: CGRect, of image: CGImage, in context: CGContext) {
        let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard area.width >= 1, area.height >= 1, let piece = image.cropping(to: area) else { return }
        // Blocks of about a third of the shorter side, and never smaller than twelve pixels.
        let block = max(min(area.width, area.height) / 3, 12).rounded(.down)
        let columns = max(Int(area.width / block), 1), rows = max(Int(area.height / block), 1)
        guard let small = Self.context(width: columns, height: rows) else { return }
        small.interpolationQuality = .medium
        small.draw(piece, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        guard let mosaic = small.makeImage() else { return }
        context.saveGState()
        context.interpolationQuality = .none
        // The context still has its origin at the bottom left here.
        context.draw(mosaic, in: CGRect(x: area.minX, y: CGFloat(image.height) - area.maxY, width: area.width, height: area.height))
        context.restoreGState()
    }

    /// Sets the picture on a soft background with room around it, round corners and a shadow.
    private static func dress(_ image: CGImage, with dressing: Dressing, scale: CGFloat) -> CGImage? {
        let padding = (dressing.padding * scale).rounded(), width = image.width + Int(padding) * 2, height = image.height + Int(padding) * 2
        guard let context = context(width: width, height: height) else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let colors = [CGColor(srgbRed: 0.93, green: 0.90, blue: 0.98, alpha: 1), CGColor(srgbRed: 0.80, green: 0.72, blue: 0.93, alpha: 1)] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])
        }
        let frame = CGRect(x: padding, y: padding, width: CGFloat(image.width), height: CGFloat(image.height))
        let shape = CGPath(roundedRect: frame, cornerWidth: dressing.corner * scale, cornerHeight: dressing.corner * scale, transform: nil)
        if dressing.hasShadow {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 30 * scale, color: CGColor(srgbRed: 0.1, green: 0.05, blue: 0.2, alpha: 0.35))
            context.addPath(shape)
            context.setFillColor(paper)
            context.fillPath()
            context.restoreGState()
        }
        context.addPath(shape)
        context.clip()
        context.draw(image, in: frame)
        return context.makeImage()
    }
}
