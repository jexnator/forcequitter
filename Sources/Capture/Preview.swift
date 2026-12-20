#if DEBUG
import AppKit
import CaptureCore
import DesignKit
import ModuleKit
import SwiftUI

/// Capture with a drawn desktop instead of a real one, for screenshots. Debug builds only.
@MainActor
public enum CapturePreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    /// Never asked for a picture: the previews only show the lists.
    private struct NoShooter: Shooting {
        var isAllowed: Bool { true }
        func askForAccess() {}
        func windows() async -> [WindowInfo] { [] }
        func capture(_ target: Target) async -> Shot? { nil }
    }

    /// A window with a few lines in it, as something to draw on.
    public static func sample(width: Int = 1280, height: Int = 800) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        context.setFillColor(CGColor(srgbRed: 0.97, green: 0.97, blue: 0.96, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.setFillColor(CGColor(srgbRed: 0.90, green: 0.90, blue: 0.88, alpha: 1))
        context.fill(CGRect(x: 0, y: h - 72, width: w, height: 72))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: h - 72))
        for (index, color) in [(0, CGColor(srgbRed: 0.93, green: 0.36, blue: 0.34, alpha: 1)), (1, CGColor(srgbRed: 0.96, green: 0.74, blue: 0.25, alpha: 1)),
                               (2, CGColor(srgbRed: 0.35, green: 0.78, blue: 0.33, alpha: 1))] {
            context.setFillColor(color)
            context.fillEllipse(in: CGRect(x: 28 + CGFloat(index) * 34, y: h - 48, width: 22, height: 22))
        }
        context.setFillColor(CGColor(srgbRed: 0.78, green: 0.78, blue: 0.76, alpha: 1))
        for row in 0..<7 { context.fill(CGRect(x: 36, y: h - 150 - CGFloat(row) * 54, width: 180 + CGFloat(row * 37 % 60), height: 18)) }
        context.setFillColor(CGColor(srgbRed: 0.72, green: 0.72, blue: 0.70, alpha: 1))
        for row in 0..<9 { context.fill(CGRect(x: 360, y: h - 160 - CGFloat(row) * 48, width: 520 + CGFloat(row * 91 % 300), height: 16)) }
        return context.makeImage()
    }

    /// A folder with a few captures in it, made on the spot.
    private static func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "forcequitter-preview-captures", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        guard let image = sample() else { return folder }
        for minute in [50, 41, 12] {
            _ = try? Export.save(image, scale: 2, to: folder, at: Date(timeIntervalSince1970: 1_797_775_200 + Double(minute * 60 + 12)))
        }
        return folder
    }

    private static func scene(_ name: String, folder: URL?, displays: [DisplayChoice] = [DisplayChoice(id: 1, name: "Built-in Retina Display")],
                              setup: @escaping @MainActor @Sendable (CaptureModel) -> Void = { _ in }) -> Scene {
        let real = CaptureModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            var world = CaptureModel.World(shooter: NoShooter())
            world.folder = folder ?? FileManager.default.temporaryDirectory.appending(path: "forcequitter-preview-none")
            world.displays = { displays }
            world.pin = { _, _ in {} }
            let model = CaptureModel(context: context, world: world)
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("capture", folder: folder(), displays: [DisplayChoice(id: 1, name: "Built-in Retina Display"), DisplayChoice(id: 2, name: "MERIDIAN 34W")]),
        scene("capture-empty", folder: nil),
    ]

    /// The editor with a few things drawn and one of them selected, as a view to render.
    public static func editor() -> AnyView? {
        guard let image = sample(), let model = CanvasModel(shot: Shot(image: image, scale: 2)) else { return nil }
        func draw(_ tool: CanvasModel.Tool, _ ink: Ink, _ width: CGFloat, from start: CGPoint, to end: CGPoint) {
            model.tool = tool
            model.setInk(ink)
            model.setWidth(width)
            model.settleStyle()
            model.press(at: start)
            model.drag(to: end)
            model.release()
        }
        draw(.box, .violet, 3, from: CGPoint(x: 340, y: 130), to: CGPoint(x: 1010, y: 230))
        draw(.arrow, .red, 5, from: CGPoint(x: 1130, y: 420), to: CGPoint(x: 930, y: 300))
        draw(.step, .violet, 3, from: CGPoint(x: 330, y: 150), to: CGPoint(x: 330, y: 150))
        draw(.step, .violet, 3, from: CGPoint(x: 330, y: 300), to: CGPoint(x: 330, y: 300))
        draw(.hide, .violet, 3, from: CGPoint(x: 360, y: 430), to: CGPoint(x: 900, y: 520))
        draw(.ellipse, .green, 4, from: CGPoint(x: 30, y: 560), to: CGPoint(x: 280, y: 660))
        draw(.line, .blue, 2, from: CGPoint(x: 360, y: 600), to: CGPoint(x: 880, y: 600))
        model.tool = .text
        model.setInk(.amber)
        model.setWidth(6)
        model.settleStyle()
        model.press(at: CGPoint(x: 940, y: 440))
        model.type("Starts here")
        model.commitTyping()
        // Selected, so that the handles show.
        model.tool = .select
        model.press(at: CGPoint(x: 1030, y: 360))
        model.release()
        let canvas = CanvasView(model: model)
        let actions = CanvasActions(copy: {}, save: {}, pin: {}, read: {}, close: {})
        let pane = EditorPane(canvas: canvas, tools: NSHostingView(rootView: Toolbar(model: model, actions: actions)), size: model.size, scale: 2)
        return AnyView(Hosted(view: pane).frame(width: 960, height: 640))
    }

    /// The tools on their own, at their real size.
    public static func toolbar() -> AnyView? {
        guard let image = sample(width: 200, height: 100), let model = CanvasModel(shot: Shot(image: image, scale: 2)) else { return nil }
        model.setInk(.red)
        model.setWidth(7)
        return AnyView(Toolbar(model: model, actions: CanvasActions(copy: {}, save: {}, pin: {}, read: {}, close: {})))
    }
}

/// Puts a view built with AppKit into a picture of a SwiftUI one.
private struct Hosted: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif
