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

    private static func scene(_ name: String, folder: URL?, setup: @escaping @MainActor @Sendable (CaptureModel) -> Void = { _ in }) -> Scene {
        let real = CaptureModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            var world = CaptureModel.World(shooter: NoShooter())
            world.folder = folder ?? FileManager.default.temporaryDirectory.appending(path: "forcequitter-preview-none")
            world.pin = { _, _ in {} }
            let model = CaptureModel(context: context, world: world)
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("capture", folder: folder()),
        scene("capture-empty", folder: nil),
    ]

    /// The editor with a few things drawn, as a view to render.
    public static func editor() -> AnyView? {
        guard let image = sample(), let model = EditorModel(shot: Shot(image: image, scale: 2)) else { return nil }
        model.tool = .box
        model.draw(from: CGPoint(x: 340, y: 130), to: CGPoint(x: 1010, y: 230), isDone: true)
        model.tool = .arrow
        model.draw(from: CGPoint(x: 1130, y: 420), to: CGPoint(x: 930, y: 300), isDone: true)
        model.tool = .step
        model.draw(from: .zero, to: CGPoint(x: 330, y: 150), isDone: true)
        model.draw(from: .zero, to: CGPoint(x: 330, y: 300), isDone: true)
        model.tool = .hide
        model.draw(from: CGPoint(x: 360, y: 430), to: CGPoint(x: 900, y: 520), isDone: true)
        model.tool = .note
        model.noteText = "Starts here"
        model.draw(from: .zero, to: CGPoint(x: 1010, y: 440), isDone: true)
        model.isDressed = true
        return AnyView(EditorView(model: model).frame(width: 900, height: 640))
    }
}
#endif
