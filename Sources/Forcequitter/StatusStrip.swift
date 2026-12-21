import AppKit
import ModuleKit
import SwiftUI

/// The readings in the menu bar: a small gauge and its number for each, drawn in the menu bar's
/// own ink. What is out of the ordinary takes the signal colour.
///
/// Everything sits on one baseline like a line of type: the gauges are as tall as the digits and
/// stand on the line the digits stand on. Numbers keep to the left of a box of fixed width, so
/// that the space between a gauge and its number never changes while the digits do.
struct StatusStrip: View {
    let indicators: [Indicator]
    /// Whether the menu bar is a dark one. It follows the wallpaper, not the app's appearance.
    let isDark: Bool
    /// Pixels per point of the screen the strip is drawn for. Bars end on whole pixels.
    var scale: CGFloat = 2

    /// Height of every gauge: what the digits next to it measure from baseline to top.
    private static let height: CGFloat = 10.5

    private var ink: Color { isDark ? .white : .black }
    private var signal: Color { isDark ? Color(red: 0.72, green: 0.52, blue: 0.96) : Color(red: 0.48, green: 0.26, blue: 0.74) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            ForEach(indicators) { indicator in
                let tint = indicator.isAlert ? signal : ink
                HStack(alignment: .firstTextBaseline, spacing: 4.5) {
                    if let gauge = indicator.gauge {
                        glyph(gauge, tint: tint)
                            // A gauge stands on the baseline like a letter does.
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                    }
                    reading(indicator.text, tint: tint)
                }
            }
        }
        .padding(.trailing, 7)
        .padding(.leading, 1)
        .frame(height: 18)
    }

    /// The number large, its unit small: "16.1" reads before "G" does.
    private func reading(_ text: String, tint: Color) -> some View {
        let parts = Self.parts(of: text)
        return (Text(parts.lead + parts.value).font(.system(size: 11.5, weight: .medium).monospacedDigit()).foregroundStyle(tint)
            + Text(parts.unit).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(tint.opacity(0.72))
            // What kept the number to the right now keeps the box as wide, behind the number.
            + Text(parts.padding).font(.system(size: 11.5, weight: .medium).monospacedDigit()))
            .fixedSize()
    }

    /// Splits a reading into a leading sign, the number, its unit and the padding that keeps its width.
    static func parts(of text: String) -> (lead: String, value: String, unit: String, padding: String) {
        let padding = String(text.filter { $0 == "\u{2007}" })
        let plain = text.filter { $0 != "\u{2007}" }
        let lead = String(plain.prefix { !$0.isNumber })
        let value = String(plain.dropFirst(lead.count).prefix { $0.isNumber || $0 == "." || $0 == "," })
        return (lead, value, String(plain.dropFirst(lead.count + value.count)), padding)
    }

    /// A length that ends on a whole pixel, so that small shapes stay crisp on any screen.
    private func snapped(_ length: CGFloat) -> CGFloat {
        (length * scale).rounded() / scale
    }

    @ViewBuilder
    private func glyph(_ gauge: Indicator.Gauge, tint: Color) -> some View {
        let height = Self.height
        switch gauge {
        case .bars(let values, let isMinor):
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    let isFaint = isMinor.indices.contains(index) && isMinor[index]
                    RoundedRectangle(cornerRadius: 0.75, style: .continuous).fill(tint.opacity(0.24))
                        .overlay(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 0.75, style: .continuous).fill(tint.opacity(isFaint ? 0.62 : 1))
                                .frame(height: max(snapped(height * min(max(value, 0), 1)), snapped(1.5)))
                        }
                        .frame(width: 2, height: height)
                }
            }
        case .ring(let share):
            Circle().stroke(tint.opacity(0.26), lineWidth: 2.2)
                .overlay {
                    Circle().trim(from: 0, to: min(max(share, 0.03), 1))
                        .stroke(tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .padding(1.1)
                .frame(width: height, height: height)
        case .column(let share):
            // A thermometer: a bulb that is always full, and a stem that fills with the reading.
            let stem = height - 4
            VStack(spacing: -1.5) {
                Capsule(style: .circular).fill(tint.opacity(0.26))
                    .overlay(alignment: .bottom) { Capsule(style: .circular).fill(tint).frame(height: max(snapped(stem * min(max(share, 0), 1)), snapped(1.5))) }
                    .frame(width: 3, height: stem)
                Circle().fill(tint).frame(width: 5.5, height: 5.5)
            }
            .frame(width: 6, height: height)
        case .trace(let values):
            Trace(values: values, isClosed: true).fill(tint.opacity(0.26))
                .overlay { Trace(values: values, isClosed: false).stroke(tint, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)) }
                .frame(width: 22, height: height)
        }
    }

    /// The strip as a picture for the status item, at the sharpness of the screen it sits on.
    @MainActor
    static func image(_ indicators: [Indicator], isDark: Bool, scale: CGFloat) -> NSImage? {
        guard !indicators.isEmpty else { return nil }
        let renderer = ImageRenderer(content: StatusStrip(indicators: indicators, isDark: isDark, scale: scale))
        renderer.scale = scale
        return renderer.nsImage
    }
}

extension StatusStrip {
    /// The readings and the mark side by side as one picture, at the sharpness of the screen.
    /// - Parameter isDark: Whether the menu bar is a dark one: an idle mark is a shape to be
    ///   filled with the ink of the menu bar, the way macOS fills one that stands alone.
    @MainActor
    static func joined(_ strip: NSImage, with mark: NSImage, isDark: Bool, scale: CGFloat) -> NSImage {
        let gap: CGFloat = 6, height: CGFloat = 18
        let size = CGSize(width: ceil(strip.size.width) + gap + mark.size.width, height: height)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return mark }
        // Its size in points first: the context takes its scale from it.
        bitmap.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return mark }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // On whole pixels, so that nothing is blurred on the way.
        let snap = { (value: CGFloat) in (value * scale).rounded() / scale }
        strip.draw(in: CGRect(x: 0, y: snap((height - strip.size.height) / 2), width: strip.size.width, height: strip.size.height))
        let frame = CGRect(x: size.width - mark.size.width, y: snap((height - mark.size.height) / 2), width: mark.size.width, height: mark.size.height)
        mark.draw(in: frame)
        if mark.isTemplate {
            (isDark ? NSColor.white : NSColor.black).set()
            frame.fill(using: .sourceAtop)
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        image.accessibilityDescription = "Forcequitter"
        return image
    }
}

/// A line through values between 0 and 1, oldest on the left; closed down to the floor for filling.
private struct Trace: Shape {
    let values: [Double]
    let isClosed: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Too little to draw a line through is drawn as the floor it will rise from.
        let values = values.count > 1 ? values : [0, 0]
        let points = values.enumerated().map { index, value in
            CGPoint(x: rect.minX + rect.width * CGFloat(index) / CGFloat(values.count - 1), y: rect.maxY - 0.6 - (rect.height - 1.2) * CGFloat(min(max(value, 0), 1)))
        }
        path.addLines(points)
        if isClosed {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}
