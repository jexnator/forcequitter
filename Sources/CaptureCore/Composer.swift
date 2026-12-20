import CoreGraphics
import CoreText
import Foundation

/// Text on a capture, measured and drawn the same way.
enum Lettering {
    static func line(_ text: String, size: CGFloat) -> CTLine {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true]
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
    }

    /// Lines of the text as they were typed; an empty one still takes its height.
    static func lines(of text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    static func lineHeight(_ style: Style, scale: CGFloat) -> CGFloat {
        ceil(style.textSize * scale * 1.25)
    }

    static func size(of text: String, style: Style, scale: CGFloat) -> CGSize {
        let lines = lines(of: text.isEmpty ? " " : text)
        let width = lines.map { CTLineGetBoundsWithOptions(line($0.isEmpty ? " " : $0, size: style.textSize * scale), []).width }.max() ?? 0
        return CGSize(width: ceil(width) + 4 * scale, height: lineHeight(style, scale: scale) * CGFloat(lines.count))
    }
}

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
        for annotation in annotations {
            let style = annotation.style, ink = style.ink.color
            context.setStrokeColor(ink)
            context.setFillColor(ink)
            context.setLineWidth(style.width * scale)
            switch annotation.kind {
            case .redaction:
                break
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
                arrow(from: from, to: to, width: style.width * scale, in: context)
            case .step(let center, let number):
                let radius = style.badgeRadius * scale
                context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                let line = Lettering.line(String(number), size: radius * 1.05), bounds = CTLineGetBoundsWithOptions(line, [.useOpticalBounds])
                draw(line, at: CGPoint(x: center.x - bounds.midX, y: center.y + bounds.midY), color: style.ink.contrast, in: context)
            case .text(let origin, let text):
                let lineHeight = Lettering.lineHeight(style, scale: scale)
                for (index, words) in Lettering.lines(of: text).enumerated() where !words.isEmpty {
                    let line = Lettering.line(words, size: style.textSize * scale)
                    let baseline = CGPoint(x: origin.x + 2 * scale, y: origin.y + lineHeight * (CGFloat(index) + 0.8))
                    // A thin rim in the opposite tone keeps the words readable on anything.
                    context.saveGState()
                    context.setTextDrawingMode(.stroke)
                    context.setLineWidth(max(style.textSize * scale * 0.1, 1.5))
                    context.setStrokeColor(style.ink.contrast.copy(alpha: 0.85) ?? style.ink.contrast)
                    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                    context.textPosition = baseline
                    CTLineDraw(line, context)
                    context.restoreGState()
                    draw(line, at: baseline, color: ink, in: context)
                }
            }
        }
        return context.makeImage()
    }

    /// Draws text upright in a context whose y axis points down.
    private static func draw(_ line: CTLine, at baseline: CGPoint, color: CGColor, in context: CGContext) {
        context.saveGState()
        context.setTextDrawingMode(.fill)
        context.setFillColor(color)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = baseline
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func arrow(from: CGPoint, to: CGPoint, width: CGFloat, in context: CGContext) {
        let length = hypot(to.x - from.x, to.y - from.y)
        guard length > 1 else { return }
        // The head grows with the line, and never takes more than most of a short arrow.
        let head = min(width * 4.5 + 4, length * 0.6), angle = atan2(to.y - from.y, to.x - from.x)
        // The shaft ends inside the head, so its round cap does not blunt the tip.
        let neck = CGPoint(x: to.x - cos(angle) * head * 0.8, y: to.y - sin(angle) * head * 0.8)
        context.move(to: from)
        context.addLine(to: neck)
        context.strokePath()
        context.move(to: to)
        context.addLine(to: CGPoint(x: to.x - cos(angle - 0.45) * head, y: to.y - sin(angle - 0.45) * head))
        context.addLine(to: CGPoint(x: to.x - cos(angle + 0.45) * head, y: to.y - sin(angle + 0.45) * head))
        context.closePath()
        context.fillPath()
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
