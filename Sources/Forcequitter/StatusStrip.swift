import AppKit
import ModuleKit
import SwiftUI

/// The readings in the menu bar: a small gauge and its number for each, drawn in the menu bar's
/// own ink. What is out of the ordinary takes the signal colour.
struct StatusStrip: View {
    let indicators: [Indicator]
    /// Whether the menu bar is a dark one. It follows the wallpaper, not the app's appearance.
    let isDark: Bool

    private var ink: Color { isDark ? .white : .black }
    private var signal: Color { isDark ? Color(red: 0.72, green: 0.52, blue: 0.96) : Color(red: 0.48, green: 0.26, blue: 0.74) }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(indicators) { indicator in
                let tint = indicator.isAlert ? signal : ink
                HStack(spacing: 4) {
                    if let gauge = indicator.gauge { glyph(gauge, tint: tint) }
                    Text(indicator.text)
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(tint)
                        .fixedSize()
                }
            }
        }
        .padding(.trailing, 6)
        .frame(height: 18)
    }

    @ViewBuilder
    private func glyph(_ gauge: Indicator.Gauge, tint: Color) -> some View {
        switch gauge {
        case .bars(let values, let isMinor):
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    let isFaint = isMinor.indices.contains(index) && isMinor[index]
                    RoundedRectangle(cornerRadius: 1, style: .continuous).fill(tint.opacity(0.25))
                        .overlay(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 1, style: .continuous).fill(tint.opacity(isFaint ? 0.6 : 1))
                                .frame(height: max(12 * min(max(value, 0), 1), 1.5))
                        }
                        .frame(width: 2, height: 12)
                }
            }
        case .ring(let share):
            Circle().stroke(tint.opacity(0.28), lineWidth: 2.6)
                .overlay {
                    Circle().trim(from: 0, to: min(max(share, 0.02), 1))
                        .stroke(tint, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 11, height: 11)
                .padding(1.3)
        case .column(let share):
            // A thermometer: a bulb that is always full, and a stem that fills with the reading.
            VStack(spacing: -1.5) {
                Capsule().fill(tint.opacity(0.28))
                    .overlay(alignment: .bottom) { Capsule().fill(tint).frame(height: max(8.5 * min(max(share, 0), 1), 1.5)) }
                    .frame(width: 3, height: 8.5)
                Circle().fill(tint).frame(width: 6, height: 6)
            }
            .frame(width: 6, height: 13)
        case .trace(let values):
            Trace(values: values, isClosed: true).fill(tint.opacity(0.28))
                .overlay { Trace(values: values, isClosed: false).stroke(tint, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)) }
                .frame(width: 22, height: 12)
        }
    }

    /// The strip as a picture for the status item, at the sharpness of the screen it sits on.
    @MainActor
    static func image(_ indicators: [Indicator], isDark: Bool, scale: CGFloat) -> NSImage? {
        guard !indicators.isEmpty else { return nil }
        let renderer = ImageRenderer(content: StatusStrip(indicators: indicators, isDark: isDark))
        renderer.scale = scale
        return renderer.nsImage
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
