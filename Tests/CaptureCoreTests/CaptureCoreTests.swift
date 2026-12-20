import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import CaptureCore

/// A plain picture to draw on, and a way to look at single pixels of the result.
private enum Canvas {
    static func blank(_ width: Int, _ height: Int, gray: CGFloat = 1) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// Black text on white, large enough to read.
    static func text(_ lines: [String], width: Int = 1200, height: Int = 400) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        let font = CTFontCreateWithName("Helvetica" as CFString, 56, nil)
        for (index, line) in lines.enumerated() {
            let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true]
            context.textPosition = CGPoint(x: 60, y: CGFloat(height) - 110 - CGFloat(index) * 110)
            CTLineDraw(CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, line as CFString, attributes as CFDictionary)), context)
        }
        return context.makeImage()!
    }

    /// Red, green and blue of a pixel, counted from the top left like the annotations.
    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return [Int(bytes[0]), Int(bytes[1]), Int(bytes[2])]
    }

    static let ink = [0x7B, 0x42, 0xBC], white = [255, 255, 255]

    static func isInk(_ pixel: [Int]) -> Bool {
        zip(pixel, ink).allSatisfy { abs($0 - $1) <= 3 }
    }
}

struct ComposerTests {
    @Test func annotationsAreDrawnWhereTheyWerePlacedCountedFromTheTopLeft() throws {
        let image = Canvas.blank(400, 300)
        let marks = [
            Annotation(id: 1, kind: .box(CGRect(x: 20, y: 30, width: 120, height: 60))),
            Annotation(id: 2, kind: .arrow(from: CGPoint(x: 200, y: 250), to: CGPoint(x: 360, y: 250))),
            Annotation(id: 3, kind: .step(at: CGPoint(x: 300, y: 60), number: 1)),
            Annotation(id: 4, kind: .note(at: CGPoint(x: 20, y: 200), text: "Here")),
        ]
        let result = try #require(Composer.render(image, annotations: marks, scale: 1))
        #expect(result.width == 400 && result.height == 300)
        // The frame of the box: on its top edge, not inside it.
        #expect(Canvas.isInk(Canvas.pixel(result, 80, 30)) && Canvas.pixel(result, 80, 60) == Canvas.white)
        // The shaft of the arrow, and its head at the end it points to.
        #expect(Canvas.isInk(Canvas.pixel(result, 260, 250)) && Canvas.isInk(Canvas.pixel(result, 352, 250)))
        #expect(Canvas.pixel(result, 260, 240) == Canvas.white && Canvas.pixel(result, 380, 250) == Canvas.white)
        // The badge is a filled disc, the note a filled plate.
        #expect(Canvas.isInk(Canvas.pixel(result, 290, 52)) && Canvas.pixel(result, 300, 90) == Canvas.white)
        #expect(Canvas.isInk(Canvas.pixel(result, 23, 203)))
        // Nothing drawn: the picture comes back as it was.
        let plain = try #require(Composer.render(image, annotations: [], scale: 1))
        #expect(Canvas.pixel(plain, 80, 30) == Canvas.white)
    }

    @Test func everythingScalesWithThePixelsPerPoint() throws {
        let image = Canvas.blank(400, 300)
        let box = [Annotation(id: 1, kind: .box(CGRect(x: 100, y: 100, width: 200, height: 100)))]
        let thin = try #require(Composer.render(image, annotations: box, scale: 1)), thick = try #require(Composer.render(image, annotations: box, scale: 2))
        // Three points of line: one and a half pixels to each side at 1x, three at 2x.
        #expect(Canvas.pixel(thin, 200, 97) == Canvas.white && Canvas.isInk(Canvas.pixel(thick, 200, 98)))
    }

    @Test func aRedactionCannotBeReadAndIsPartOfThePixels() async throws {
        let image = Canvas.text(["Account 4417 2290", "Nothing secret here"])
        #expect(await TextReader.read(image).contains { $0.contains("4417") })
        let hidden = try #require(Composer.render(image, annotations: [Annotation(id: 1, kind: .redaction(CGRect(x: 30, y: 30, width: 760, height: 110)))], scale: 2))
        let lines = await TextReader.read(hidden)
        #expect(!lines.contains { $0.contains("4417") || $0.contains("Account") })
        #expect(lines.contains { $0.contains("Nothing secret") }, "what lies outside stays readable")
        // Blocks, not a blur: neighbours inside a block are the same, and the area is not blank.
        #expect(Canvas.pixel(hidden, 100, 60) == Canvas.pixel(hidden, 104, 62))
        let shades = Set((0..<12).map { Canvas.pixel(hidden, 60 + $0 * 60, 85)[0] })
        #expect(shades.count > 1 || shades.first != 255)
        // A redaction that lies outside the picture, or is empty, changes nothing and breaks nothing.
        let outside = [Annotation(id: 1, kind: .redaction(CGRect(x: 5000, y: 5000, width: 50, height: 50))), Annotation(id: 2, kind: .redaction(.zero))]
        #expect(Composer.render(image, annotations: outside, scale: 2) != nil)
    }

    @Test func dressingAddsRoomRoundCornersAndABackground() throws {
        let image = Canvas.blank(300, 200, gray: 0.2)
        let dressed = try #require(Composer.render(image, annotations: [], scale: 2, dressing: Dressing(padding: 40, corner: 12, hasShadow: true)))
        #expect(dressed.width == 300 + 160 && dressed.height == 200 + 160)
        // The middle is the capture, the margin is the background, and the very corner of the
        // capture is rounded away.
        #expect(Canvas.pixel(dressed, 230, 180) == [51, 51, 51])
        let margin = Canvas.pixel(dressed, 10, 10)
        #expect(margin != [51, 51, 51] && margin[2] > 200)
        #expect(Canvas.pixel(dressed, 81, 81) != [51, 51, 51])
        // A picture too large to hold is refused instead of crashing.
        #expect(Composer.render(image, annotations: [], scale: 2, dressing: Dressing(padding: 40_000)) == nil)
    }

    @Test func annotationsCanBeMovedScaledAndPicked() {
        let arrow = Annotation(id: 1, kind: .arrow(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 110, y: 70)))
        #expect(arrow.moved(by: CGSize(width: 5, height: -5)).kind == .arrow(from: CGPoint(x: 15, y: 15), to: CGPoint(x: 115, y: 65)))
        #expect(arrow.scaled(by: 0.5).kind == .arrow(from: CGPoint(x: 5, y: 10), to: CGPoint(x: 55, y: 35)))
        #expect(arrow.bounds(scale: 1) == CGRect(x: 2, y: 12, width: 116, height: 66))
        // A box that was dragged from the bottom right is still a box.
        let box = Annotation(id: 2, kind: .box(CGRect(x: 100, y: 100, width: -40, height: -20)))
        #expect(box.bounds(scale: 2) == CGRect(x: 60, y: 80, width: 40, height: 20) && box.scaled(by: 2).kind == .box(CGRect(x: 120, y: 160, width: 80, height: 40)))
        let step = Annotation(id: 3, kind: .step(at: CGPoint(x: 50, y: 50), number: 2))
        #expect(step.bounds(scale: 2) == CGRect(x: 24, y: 24, width: 52, height: 52) && step.scaled(by: 2).kind == .step(at: CGPoint(x: 100, y: 100), number: 2))
        let note = Annotation(id: 4, kind: .note(at: CGPoint(x: 10, y: 10), text: "A longer note"))
        #expect(note.bounds(scale: 1).width > Annotation(id: 5, kind: .note(at: .zero, text: "A")).bounds(scale: 1).width)
        #expect(note.moved(by: CGSize(width: 1, height: 2)).kind == .note(at: CGPoint(x: 11, y: 12), text: "A longer note"))
    }
}

struct TextReaderTests {
    @Test func textIsReadFromTopToBottom() async {
        let lines = await TextReader.read(Canvas.text(["Forcequitter reads this", "and this line as well"]))
        #expect(lines.count == 2 && lines[0].contains("Forcequitter") && lines[1].contains("line as well"))
        #expect(await TextReader.read(Canvas.blank(300, 200)).isEmpty)
    }
}

@Suite(.serialized)
struct ExportTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let noon = Date(timeIntervalSince1970: 1_797_768_612)

    @Test func capturesAreNamedByTheMomentTheyWereTaken() {
        #expect(Export.name(at: noon, in: TimeZone(identifier: "Europe/Zurich")!) == "Capture 2026-12-20 at 13.10.12")
        #expect(Export.name(at: noon, in: TimeZone(identifier: "UTC")!) == "Capture 2026-12-20 at 12.10.12")
    }

    @Test func aCaptureIsSavedOnceAndNeverOverwritesAnother() throws {
        let image = Canvas.blank(640, 400, gray: 0.5)
        let first = try Export.save(image, scale: 2, to: folder, at: noon), second = try Export.save(image, scale: 2, to: folder, at: noon)
        #expect(first != second && second.lastPathComponent.hasSuffix(" 2.png") && FileManager.default.fileExists(atPath: first.path))
        let later = try Export.save(image, scale: 1, to: folder, at: noon.addingTimeInterval(90))
        // Files of other programs in the same folder are not ours to list.
        try Data("x".utf8).write(to: folder.appending(path: "Screenshot.png"))
        try Data("x".utf8).write(to: folder.appending(path: "Capture notes.txt"))
        // The folder may come back under another spelling of the same path, so names are compared.
        let names = [later, second, first].map(\.lastPathComponent)
        #expect(Export.recent(in: folder).map(\.lastPathComponent) == names && Export.recent(in: folder, limit: 2).map(\.lastPathComponent) == Array(names.prefix(2)))
        #expect(Export.recent(in: folder.appending(path: "missing")).isEmpty)

        // The density travels with the file, so the picture opens at the size it had on screen.
        let loaded = try #require(Export.load(first))
        #expect(loaded.scale == 2 && loaded.image.width == 640 && Export.load(later)?.scale == 1)
        let preview = try #require(Export.thumbnail(of: first, side: 120))
        #expect(max(preview.width, preview.height) == 120)
        #expect(Export.load(folder.appending(path: "nothing.png")) == nil && Export.thumbnail(of: folder.appending(path: "nothing.png"), side: 120) == nil)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func capturesGoToAFolderOfTheirOwn() {
        #expect(Export.folder.lastPathComponent == "Forcequitter" && Export.folder.path.contains("/Pictures/"))
    }
}
