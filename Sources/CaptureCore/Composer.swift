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
                context.setFillColor(ink)
            case .box(let rect):
                let box = rect.standardized, corner = min(style.width * 1.5 * scale, box.width / 2, box.height / 2)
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
                let line = Lettering.line(String(number), size: radius * 1.05), bounds = CTLineGetBoundsWithOptions(line, [.useOpticalBounds])
                draw(line, at: CGPoint(x: center.x - bounds.midX, y: center.y + bounds.midY), color: style.ink.contrast, in: context)
            case .text(let origin, let text):
                write(text, at: origin, style: style, scale: scale, in: context)
            }
        }
        return context.makeImage()
    }

    /// Sets words on the picture: first a rim in the opposite tone, which keeps them readable on
    /// anything, then the words themselves, with the lines under and through them where asked for.
    private static func write(_ text: String, at origin: CGPoint, style: Style, scale: CGFloat, in context: CGContext) {
        let size = style.textSize * scale, (font, isLeaned) = Lettering.cut(style, size: size)
        let lineHeight = Lettering.lineHeight(style, scale: scale), drop = Lettering.baseline(style, scale: scale)
        // Upright in a context whose y axis points down, and leaned over where the typeface cannot do it itself.
        let upright = CGAffineTransform(a: 1, b: 0, c: isLeaned ? Lettering.lean : 0, d: -1, tx: 0, ty: 0)
        // The lines sit where the font says they belong, and are as thick as it draws them.
        let rule = max(CTFontGetUnderlineThickness(font), scale / 2), under = -CTFontGetUnderlinePosition(font), through = -CTFontGetXHeight(font) / 2
        let rim = max(size * (style.heft == .light ? 0.06 : style.heft == .bold ? 0.1 : 0.08), scale * 0.75)
        var rows: [(line: CTLine, baseline: CGPoint, rules: [CGRect])] = []
        for (index, words) in Lettering.lines(of: text).enumerated() where !words.isEmpty {
            let line = Lettering.line(words, style: style, scale: scale), width = CTLineGetBoundsWithOptions(line, []).width
            let baseline = CGPoint(x: origin.x + Lettering.inset(scale: scale), y: origin.y + lineHeight * CGFloat(index) + drop)
            let offsets = (style.isUnderlined ? [under] : []) + (style.isStruck ? [through] : [])
            rows.append((line, baseline, offsets.map { CGRect(x: baseline.x, y: baseline.y + $0 - rule / 2, width: width, height: rule) }))
        }
        let shade = style.ink.contrast.copy(alpha: 0.85) ?? style.ink.contrast
        context.saveGState()
        context.setLineWidth(rim)
        context.setStrokeColor(shade)
        for row in rows {
            context.setTextDrawingMode(.stroke)
            context.textMatrix = upright
            context.textPosition = row.baseline
            CTLineDraw(row.line, context)
            row.rules.forEach { context.stroke($0) }
        }
        context.restoreGState()
        context.setFillColor(style.ink.color)
        for row in rows {
            draw(row.line, at: row.baseline, color: style.ink.color, matrix: upright, in: context)
            row.rules.forEach { context.fill($0) }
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

    /// An arrow that is told from a plain line at a glance. The shaft sets off fine and swells
    /// on its way, then breaks off, and the head stands on its own in front of it: a dart with
    /// its back cut in. The break is the mark of this app, the gap in its kill switch. A rim in
    /// the opposite tone lets the arrow show on whatever it crosses.
    private static func arrow(from: CGPoint, to: CGPoint, style: Style, scale: CGFloat, in context: CGContext) {
        let width = style.width * scale, length = hypot(to.x - from.x, to.y - from.y)
        guard length > 1 else { return }
        let along = CGPoint(x: (to.x - from.x) / length, y: (to.y - from.y) / length), across = CGPoint(x: -along.y, y: along.x)
        func point(_ distance: CGFloat, _ offset: CGFloat) -> CGPoint {
            CGPoint(x: from.x + along.x * distance + across.x * offset, y: from.y + along.y * distance + across.y * offset)
        }
        // The head grows with the line, and never takes more than a good half of a short arrow.
        let head = min(width * 4.4 + 5 * scale, length * 0.55), wing = head * 0.58, notch = head * 0.32
        let shaft = length - head + notch - (width * 1.3 + scale)
        let tail = max(width * 0.3, 0.4), waist = max(width * 0.72, 1.2), swell = tail + (waist - tail) * 0.3
        var parts: [CGPath] = []
        // An arrow too short for a shaft is its head alone.
        if shaft > width * 2.5 {
            let stroke = CGMutablePath()
            stroke.move(to: point(0, -tail))
            stroke.addQuadCurve(to: point(shaft, -waist), control: point(shaft * 0.6, -swell))
            stroke.addLine(to: point(shaft, waist))
            stroke.addQuadCurve(to: point(0, tail), control: point(shaft * 0.6, swell))
            stroke.closeSubpath()
            parts.append(stroke)
        }
        let dart = CGMutablePath()
        dart.move(to: point(length, 0))
        dart.addQuadCurve(to: point(length - head, -wing), control: point(length - head * 0.4, -wing * 0.34))
        dart.addLine(to: point(length - head + notch, 0))
        dart.addLine(to: point(length - head, wing))
        dart.addQuadCurve(to: point(length, 0), control: point(length - head * 0.4, wing * 0.34))
        dart.closeSubpath()
        parts.append(dart)
        // A hair of outline in the ink rounds every corner off, the tip and the tail too.
        let round = max(width * 0.35, 1)
        context.saveGState()
        context.setStrokeColor(style.ink.contrast.copy(alpha: 0.9) ?? style.ink.contrast)
        context.setLineWidth(round + max(width * 0.5, scale * 1.5))
        for part in parts {
            context.addPath(part)
            context.strokePath()
        }
        context.setStrokeColor(style.ink.color)
        context.setLineWidth(round)
        for part in parts {
            context.addPath(part)
            context.drawPath(using: .fillStroke)
        }
        context.restoreGState()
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
