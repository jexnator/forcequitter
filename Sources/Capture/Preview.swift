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
        var isAllowed = true
        func askForAccess() {}
        func windows() async -> [WindowInfo] { [] }
        func capture(_ target: Target) async -> Shot? { nil }
    }

    /// A window with a few lines in it, as something to draw on.
    public nonisolated static func sample(width: Int = 1280, height: Int = 800) -> CGImage? {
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
        // Captures of every shape: a window, a display, an ultrawide one, a line of text, a menu.
        let shapes = [(1280, 800), (1512, 982), (3440, 1440), (900, 120), (420, 760)].compactMap { sample(width: $0.0, height: $0.1) }
        guard !shapes.isEmpty else { return folder }
        // Each file is dated to the moment in its name, as a real capture is.
        func date(_ url: URL, _ moment: Date) {
            try? FileManager.default.setAttributes([.creationDate: moment, .modificationDate: moment], ofItemAtPath: url.path)
        }
        for (index, minute) in [50, 41, 36, 24, 12].enumerated() {
            let moment = Date(timeIntervalSince1970: 1_797_775_200 + Double(minute * 60 + 12))
            if let url = try? Export.save(shapes[index % shapes.count], scale: 2, to: folder, at: moment) { date(url, moment) }
        }
        // Two recordings, as far as the list is concerned: names with nothing in them.
        for minute in [47, 9] {
            let moment = Date(timeIntervalSince1970: 1_797_775_200 + Double(minute * 60 + 30))
            if let movie = try? Export.movie(in: folder, at: moment), FileManager.default.createFile(atPath: movie.path, contents: nil),
               let handle = try? FileHandle(forWritingTo: movie) {
                // As large as a short recording, without writing a byte of it.
                try? handle.truncate(atOffset: 24_300_000)
                try? handle.close()
                date(movie, moment)
            }
        }
        return folder
    }

    /// A recording that records nothing.
    private struct NoTape: Tape {
        func stop() async -> TimeInterval? { nil }
    }

    /// A laptop on the left of a wide display, their lower edges level.
    private static let desk = [DisplayChoice(id: 1, name: "Built-in Retina Display", frame: CGRect(x: -1512, y: 458, width: 1512, height: 982)),
                               DisplayChoice(id: 2, name: "Meridian 34 Ultrawide", frame: CGRect(x: 0, y: 0, width: 3440, height: 1440))]

    private static func scene(_ name: String, folder: URL?, displays: [DisplayChoice] = [desk[0]], isAllowed: Bool = true,
                              setup: @escaping @MainActor @Sendable (CaptureModel) -> Void = { _ in }) -> Scene {
        let real = CaptureModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            var world = CaptureModel.World(shooter: NoShooter(isAllowed: isAllowed))
            world.folder = folder ?? FileManager.default.temporaryDirectory.appending(path: "forcequitter-preview-none")
            world.displays = { displays }
            world.pin = { _, _ in {} }
            // The recordings of the previews have nothing in them.
            world.reel = { _ in (42, sample(width: 264, height: 172)) }
            // The clock stands at the start for the first look and forty-two seconds later from then on.
            final class Clock { var looks = 0 }
            let clock = Clock()
            world.now = {
                clock.looks += 1
                return Date(timeIntervalSince1970: 1_797_775_200 + (clock.looks > 1 ? 42 : 0))
            }
            let model = CaptureModel(context: context, world: world)
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("capture", folder: folder(), displays: desk),
        scene("capture-empty", folder: nil),
        scene("capture-permission", folder: nil, isAllowed: false),
        scene("capture-video", folder: folder(), displays: desk) { $0.area = .video },
        // The newest capture with what can be done with it unfolded.
        scene("capture-latest", folder: folder()) { model in
            model.unfolded = Export.recent(in: model.world.folder, limit: 1).first
        },
        scene("capture-pinned", folder: folder()) { model in
            Export.recent(in: model.world.folder, limit: 1).first.map { model.togglePin(CaptureItem(url: $0)) }
        },
        scene("capture-recording", folder: folder()) { model in
            model.area = .video
            model.began([(NoTape(), URL(fileURLWithPath: "/dev/null"))], of: desk[0].name)
        },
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
        draw(.mark, .amber, 3, from: CGPoint(x: 352, y: 374), to: CGPoint(x: 1010, y: 410))
        model.tool = .text
        model.setInk(.red)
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
        let pane = EditorPane(canvas: canvas, model: model, actions: CanvasActions(copy: {}, save: {}, pin: {}, read: {}, close: {}))
        return AnyView(Hosted(view: pane).frame(width: 960, height: 680))
    }

    /// The tools on their own, at their real size, with their second row out.
    public static func toolbar() -> AnyView? {
        guard let image = sample(width: 200, height: 100), let model = CanvasModel(shot: Shot(image: image, scale: 2)) else { return nil }
        model.setWidth(7)
        model.mix(hue: 0.52, saturation: 0.8, brightness: 0.9)
        model.isMixing = true
        model.tool = .text
        model.letter { $0.face = .round }
        return AnyView(Toolbar(model: model, actions: CanvasActions(copy: {}, save: {}, pin: {}, read: {}, close: {})).padding(Toolbar.margin))
    }

    /// The tools as they stand under a frame that can still be put right: none of them in hand.
    public static func looseToolbar() -> AnyView? {
        guard let image = sample(width: 200, height: 100), let model = CanvasModel(shot: Shot(image: image, scale: 2), isLoose: true) else { return nil }
        return AnyView(Toolbar(model: model, actions: CanvasActions(copy: {}, save: {}, pin: {}, read: {}, close: {})).padding(Toolbar.margin))
    }

    /// The live check of the slip in the corner.
    public static func checkSlip() -> String { SlipWindow.check() }

    /// The slips that stand in the corner after a copy and after a save, side by side.
    public static func slips() -> (view: AnyView, size: CGSize)? {
        guard let image = sample(width: 320, height: 200) else { return nil }
        let shot = Shot(image: image, scale: 2), size = SlipWindow.size(of: shot)
        let slips = [Slip(shot: shot, title: "Copied", offer: ("Save…", {})), Slip(shot: shot, title: "Saved", offer: ("Show", {}))]
        let row = HStack(spacing: 24) {
            ForEach(Array(slips.enumerated()), id: \.offset) { SlipView(slip: $0.element, close: {}).frame(width: size.width, height: size.height) }
        }
        return (AnyView(row.padding(24).background(Theme.frame)), CGSize(width: size.width * 2 + 72, height: size.height + 48))
    }

    /// Looks of text to check the field against: what is typed must stand where it will be drawn.
    public static let looks: [Style] = [
        Style(ink: .black, width: 6, face: .serif, heft: .regular, isItalic: true, isUnderlined: true),
        Style(ink: .violet, width: 6, face: .round, heft: .bold, isItalic: true, isStruck: true),
        Style(ink: .red, width: 4, face: .hand, heft: .light, isUnderlined: true),
        Style(ink: .blue, width: 8, face: .mono, heft: .bold),
        Style(ink: .black, width: 3, face: .sans, heft: .light),
        Style(ink: .green, width: 9, face: .marker, heft: .bold, isUnderlined: true, isStruck: true),
    ]

    /// A text in one of the looks, while it is typed or once it is drawn.
    public static func typing(_ look: Style, isDrawn: Bool) -> AnyView? {
        guard let image = sample(width: 900, height: 240), let model = CanvasModel(shot: Shot(image: image, scale: 2)) else { return nil }
        model.tool = .text
        model.setInk(look.ink)
        model.setWidth(look.width)
        model.letter { $0 = look }
        model.press(at: CGPoint(x: 330, y: 90))
        model.type("Typed just like drawn")
        if isDrawn {
            model.commitTyping()
            model.tool = .arrow
        }
        return AnyView(Hosted(view: CanvasView(model: model)).frame(width: 450, height: 120))
    }

    /// Everything that can be drawn, in every way it can look: for the eye of whoever changes the drawing.
    public static func specimen() -> CGImage? {
        SystemTypefaces.install
        guard let image = sample(width: 1600, height: 1100) else { return nil }
        var annotations: [Annotation] = []
        func add(_ kind: Annotation.Kind, _ style: Style) { annotations.append(Annotation(id: annotations.count + 1, kind: kind, style: style)) }
        // Arrows of every thickness, across light and dark, long and short.
        add(.redaction(CGRect(x: 1180, y: 60, width: 380, height: 420)), Style())
        for (index, width) in [1.0, 2, 3, 5, 8, 12].enumerated() {
            add(.arrow(from: CGPoint(x: 340, y: 110 + index * 62), to: CGPoint(x: 760, y: 96 + index * 62)), Style(ink: .violet, width: CGFloat(width)))
        }
        add(.arrow(from: CGPoint(x: 800, y: 420), to: CGPoint(x: 1000, y: 120)), Style(ink: .red, width: 3))
        add(.arrow(from: CGPoint(x: 1120, y: 100), to: CGPoint(x: 1040, y: 400)), Style(ink: .amber, width: 4))
        add(.arrow(from: CGPoint(x: 1100, y: 440), to: CGPoint(x: 1500, y: 300)), Style(ink: .white, width: 3))
        add(.arrow(from: CGPoint(x: 1220, y: 120), to: CGPoint(x: 1300, y: 120)), Style(ink: .green, width: 3))
        add(.arrow(from: CGPoint(x: 1340, y: 120), to: CGPoint(x: 1380, y: 120)), Style(ink: .green, width: 3))
        add(.arrow(from: CGPoint(x: 1420, y: 120), to: CGPoint(x: 1440, y: 120)), Style(ink: .green, width: 3))
        add(.arrow(from: CGPoint(x: 1220, y: 200), to: CGPoint(x: 1520, y: 220)), Style(ink: .black, width: 2))
        add(.line(from: CGPoint(x: 340, y: 480), to: CGPoint(x: 760, y: 480)), Style(ink: .blue, width: 3))
        // Every typeface in every weight, upright and slanted, and the lines under and through.
        for (row, face) in Face.allCases.enumerated() {
            for (column, heft) in Heft.allCases.enumerated() {
                let origin = CGPoint(x: 330 + column * 420, y: 540 + row * 84)
                add(.text(at: origin, "\(face.title) \(heft.title)"), Style(ink: column == 2 ? .violet : .black, width: 3, face: face, heft: heft))
                add(.text(at: CGPoint(x: origin.x + 210, y: origin.y), "Slanted"),
                    Style(ink: .red, width: 3, face: face, heft: heft, isItalic: true, isUnderlined: column == 1, isStruck: column == 2))
            }
        }
        add(.text(at: CGPoint(x: 36, y: 560), "Light on\ndark words"), Style(ink: .white, width: 4, face: .round, heft: .bold))
        add(.text(at: CGPoint(x: 36, y: 700), "Thin words"), Style(ink: .amber, width: 6, face: .sans, heft: .light, isUnderlined: true))
        add(.step(at: CGPoint(x: 80, y: 900), number: 1), Style(ink: .violet, width: 3))
        add(.step(at: CGPoint(x: 160, y: 900), number: 2), Style(ink: .amber, width: 5))
        add(.box(CGRect(x: 30, y: 960, width: 240, height: 100)), Style(ink: Ink(hue: 0.52, saturation: 0.8, brightness: 0.9), width: 3))
        return Composer.render(image, annotations: annotations, scale: 2)
    }

    /// Every colour that is at hand on every kind of ground a screenshot can have, from a
    /// white page to a black one and one in a colour of its own: for the eye of whoever
    /// changes the colours.
    public static func grounds() -> CGImage? {
        SystemTypefaces.install
        let tones: [(red: CGFloat, green: CGFloat, blue: CGFloat)] = [(1, 1, 1), (0.93, 0.93, 0.92), (0.5, 0.5, 0.5), (0.12, 0.12, 0.13), (0, 0, 0), (0.85, 0.2, 0.18)]
        let width = 1_780, band = 200, height = band * tones.count
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        for (row, tone) in tones.enumerated() {
            context.setFillColor(CGColor(srgbRed: tone.red, green: tone.green, blue: tone.blue, alpha: 1))
            context.fill(CGRect(x: 0, y: height - (row + 1) * band, width: width, height: band))
        }
        guard let image = context.makeImage() else { return nil }
        var annotations: [Annotation] = []
        func add(_ kind: Annotation.Kind, _ ink: Ink, _ width: CGFloat) { annotations.append(Annotation(id: annotations.count + 1, kind: kind, style: Style(ink: ink, width: width))) }
        for row in tones.indices {
            for (column, preset) in Ink.presets.enumerated() {
                let x = 30 + column * 250, y = row * band
                add(.arrow(from: CGPoint(x: x, y: y + 160), to: CGPoint(x: x + 80, y: y + 50)), preset.ink, 3)
                add(.box(CGRect(x: x + 96, y: y + 36, width: 66, height: 52)), preset.ink, 3)
                add(.step(at: CGPoint(x: x + 129, y: y + 140), number: column + 1), preset.ink, 3)
                add(.text(at: CGPoint(x: x + 172, y: y + 30), "Aa"), preset.ink, 5)
                add(.line(from: CGPoint(x: x + 176, y: y + 160), to: CGPoint(x: x + 232, y: y + 116)), preset.ink, 1.5)
            }
        }
        return Composer.render(image, annotations: annotations, scale: 2)
    }
}

/// Puts a view built with AppKit into a picture of a SwiftUI one.
private struct Hosted: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif
