import CoreGraphics
import CoreText
import Foundation

/// Text on a plate, measured and drawn the same way.
enum Note {
    static func line(_ text: String, scale: CGFloat) -> CTLine {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, Stroke.text * scale, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, Stroke.text * scale, nil)
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true]
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
    }

    static func size(of text: String, scale: CGFloat) -> CGSize {
        let bounds = CTLineGetBoundsWithOptions(line(text.isEmpty ? " " : text, scale: scale), [])
        return CGSize(width: ceil(bounds.width) + 16 * scale, height: ceil(Stroke.text * scale * 1.25) + 10 * scale)
    }
}

/// Bakes annotations into a capture and dresses the result up. Plain Core Graphics, so what is
/// saved is exactly what was drawn, on any Mac.
public enum Composer {
    /// The signal colour of the app, which is also the colour of everything drawn on a capture.
    static let ink = CGColor(srgbRed: 0x7B / 255, green: 0x42 / 255, blue: 0xBC / 255, alpha: 1)
    private static let paper = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    /// - Parameters:
    ///   - scale: Pixels per point of the capture: 2 for a Retina screen.
    ///   - dressing: Padding, round corners and a shadow around the picture; nil leaves it bare.
    public static func render(_ image: CGImage, annotations: [Annotation], scale: CGFloat = 2, dressing: Dressing? = nil) -> CGImage? {
        guard let marked = mark(image, annotations: annotations, scale: scale) else { return nil }
        return dressing.map { dress(marked, with: $0, scale: scale) } ?? marked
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
        context.setStrokeColor(ink)
        context.setFillColor(ink)
        context.setLineWidth(Stroke.line * scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for annotation in annotations {
            switch annotation.kind {
            case .redaction:
                break
            case .box(let rect):
                context.addPath(CGPath(roundedRect: rect.standardized, cornerWidth: min(Stroke.corner * scale, rect.width / 2),
                                       cornerHeight: min(Stroke.corner * scale, rect.height / 2), transform: nil))
                context.strokePath()
            case .arrow(let from, let to):
                arrow(from: from, to: to, scale: scale, in: context)
            case .step(let center, let number):
                let radius = Stroke.badge * scale
                context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                let line = Note.line(String(number), scale: scale), bounds = CTLineGetBoundsWithOptions(line, [.useOpticalBounds])
                draw(line, at: CGPoint(x: center.x - bounds.midX, y: center.y + bounds.midY), color: paper, in: context)
            case .note(let origin, let text):
                let size = Note.size(of: text, scale: scale), plate = CGRect(origin: origin, size: size)
                context.addPath(CGPath(roundedRect: plate, cornerWidth: Stroke.corner * scale, cornerHeight: Stroke.corner * scale, transform: nil))
                context.fillPath()
                draw(Note.line(text, scale: scale), at: CGPoint(x: origin.x + 8 * scale, y: origin.y + size.height - 8 * scale), color: paper, in: context)
            }
        }
        return context.makeImage()
    }

    /// Draws text upright in a context whose y axis points down.
    private static func draw(_ line: CTLine, at baseline: CGPoint, color: CGColor, in context: CGContext) {
        context.saveGState()
        context.setFillColor(color)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = baseline
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func arrow(from: CGPoint, to: CGPoint, scale: CGFloat, in context: CGContext) {
        let length = hypot(to.x - from.x, to.y - from.y)
        guard length > 1 else { return }
        let head = min(Stroke.head * scale, length * 0.6), angle = atan2(to.y - from.y, to.x - from.x)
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
        // Blocks of about a sixth of the shorter side, and never fewer than three of them.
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
