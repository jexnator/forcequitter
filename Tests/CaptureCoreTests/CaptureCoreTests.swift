import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ScreenCaptureKit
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

    static let ink = [0xA2, 0x59, 0xFF], white = [255, 255, 255]

    static func isInk(_ pixel: [Int]) -> Bool {
        zip(pixel, ink).allSatisfy { abs($0 - $1) <= 3 }
    }

    /// Whether a pixel of a white picture is bare: white, or no more than the grey of the soft
    /// shadow under something that was drawn. Never a colour.
    static func isBare(_ pixel: [Int]) -> Bool {
        pixel[0] >= 150 && abs(pixel[0] - pixel[1]) <= 2 && abs(pixel[1] - pixel[2]) <= 2
    }
}

struct ComposerTests {
    @Test func annotationsAreDrawnWhereTheyWerePlacedCountedFromTheTopLeft() throws {
        let image = Canvas.blank(400, 300)
        let marks = [
            Annotation(id: 1, kind: .box(CGRect(x: 20, y: 30, width: 120, height: 60))),
            Annotation(id: 2, kind: .arrow(from: CGPoint(x: 200, y: 250), to: CGPoint(x: 360, y: 250))),
            Annotation(id: 3, kind: .step(at: CGPoint(x: 300, y: 60), number: 1)),
            Annotation(id: 4, kind: .line(from: CGPoint(x: 20, y: 150), to: CGPoint(x: 180, y: 150))),
            Annotation(id: 5, kind: .ellipse(CGRect(x: 220, y: 120, width: 100, height: 60))),
        ]
        let result = try #require(Composer.render(image, annotations: marks, scale: 1))
        #expect(result.width == 400 && result.height == 300)
        // The frame of the box: on its top edge, not inside it.
        #expect(Canvas.isInk(Canvas.pixel(result, 80, 30)) && Canvas.pixel(result, 80, 60) == Canvas.white)
        // The shaft of the arrow, and its head at the end it points to.
        #expect(Canvas.isInk(Canvas.pixel(result, 260, 250)) && Canvas.isInk(Canvas.pixel(result, 352, 250)))
        #expect(Canvas.pixel(result, 260, 240) == Canvas.white && Canvas.pixel(result, 380, 250) == Canvas.white)
        // The badge is a filled disc, the line a line, the ellipse a ring.
        #expect(Canvas.isInk(Canvas.pixel(result, 290, 52)) && Canvas.pixel(result, 300, 90) == Canvas.white)
        #expect(Canvas.isInk(Canvas.pixel(result, 100, 150)) && Canvas.pixel(result, 100, 158) == Canvas.white)
        #expect(Canvas.isInk(Canvas.pixel(result, 220, 150)) && Canvas.pixel(result, 270, 150) == Canvas.white)
        // Nothing drawn: the picture comes back as it was.
        let plain = try #require(Composer.render(image, annotations: [], scale: 1))
        #expect(Canvas.pixel(plain, 80, 30) == Canvas.white)
    }

    @Test func everythingHasItsOwnColourAndThickness() throws {
        let image = Canvas.blank(400, 300)
        // Half a pixel down, so that the one-pixel line covers a row of pixels and not two halves.
        let thin = Annotation(id: 1, kind: .line(from: CGPoint(x: 20, y: 100.5), to: CGPoint(x: 380, y: 100.5)), style: Style(ink: .red, width: 1))
        let thick = Annotation(id: 2, kind: .line(from: CGPoint(x: 20, y: 200), to: CGPoint(x: 380, y: 200)), style: Style(ink: .blue, width: 12))
        let result = try #require(Composer.render(image, annotations: [thin, thick], scale: 1))
        let red = Canvas.pixel(result, 200, 100), blue = Canvas.pixel(result, 200, 200)
        #expect(red[0] > 200 && red[2] < 90 && blue[2] > 200 && blue[0] < 80)
        // One point of line stays within a pixel; twelve reach five pixels to each side. Past
        // that there is the shadow at most, and further out nothing at all.
        #expect(Canvas.isBare(Canvas.pixel(result, 200, 102)) && Canvas.pixel(result, 200, 205) == blue && Canvas.isBare(Canvas.pixel(result, 200, 207)))
        #expect(Canvas.pixel(result, 200, 112) == Canvas.white && Canvas.pixel(result, 200, 222) == Canvas.white && Canvas.pixel(result, 200, 180) == Canvas.white)
        // A width outside the slider's range is brought back into it.
        #expect(Style(width: 40).width == 12 && Style(width: 0).width == 1)
        // Twice the pixels per point: everything twice as thick.
        let dense = try #require(Composer.render(image, annotations: [thick], scale: 2))
        #expect(Canvas.pixel(dense, 200, 210) == blue)
    }

    @Test func textIsWrittenInItsColourAndCanBeReadAgain() async throws {
        let words = Annotation(id: 1, kind: .text(at: CGPoint(x: 40, y: 40), "Deploy on Friday"), style: Style(ink: .black, width: 12))
        let result = try #require(Composer.render(Canvas.blank(1200, 300), annotations: [words], scale: 2))
        #expect(await TextReader.read(result).contains { $0.contains("Deploy on Friday") })
        // Thicker means larger, and a longer text is wider.
        let small = Annotation(id: 2, kind: .text(at: .zero, "Deploy"), style: Style(width: 2))
        #expect(words.frame(scale: 2).height > small.frame(scale: 2).height && words.frame(scale: 2).width > small.frame(scale: 2).width)
        // Two lines are twice as high as one, and a line is never tighter than a third more than its letters.
        let one = Annotation(id: 3, kind: .text(at: .zero, "one")).frame(scale: 1).height
        #expect(Annotation(id: 4, kind: .text(at: .zero, "one\ntwo")).frame(scale: 1).height == 2 * one && one >= Style().textSize * 1.3)
    }

    @Test func anArrowIsAShaftOfOneThicknessWithAHeadAndNoRim() throws {
        let arrow = Annotation(id: 1, kind: .arrow(from: CGPoint(x: 40, y: 100), to: CGPoint(x: 360, y: 100)), style: Style(width: 6))
        let result = try #require(Composer.render(Canvas.blank(400, 200), annotations: [arrow], scale: 1))
        // How many pixels of ink a column holds: how thick whatever crosses it is there.
        func thickness(_ x: Int, in picture: CGImage) -> Int { (60...140).count { Canvas.isInk(Canvas.pixel(picture, x, $0)) } }
        // The shaft is as thick at its tail as before its head, and runs into the head without a break.
        #expect((5...6).contains(thickness(60, in: result)) && thickness(60, in: result) == thickness(190, in: result) && thickness(190, in: result) == thickness(320, in: result))
        #expect((40...354).allSatisfy { Canvas.isInk(Canvas.pixel(result, $0, 100)) })
        // The head is wider than the shaft, and nothing is drawn past the point it shows to.
        #expect(thickness(343, in: result) >= 12 && Canvas.pixel(result, 366, 100) == Canvas.white)
        // No rim in another tone: beside a violet arrow on a dark ground nothing is lighter
        // than the arrow, and beside a white one on white there is its shadow and nothing darker.
        func column(_ ink: Ink, gray: CGFloat) throws -> [[Int]] {
            let marked = Annotation(id: 1, kind: .arrow(from: CGPoint(x: 40, y: 100), to: CGPoint(x: 360, y: 100)), style: Style(ink: ink, width: 6))
            let picture = try #require(Composer.render(Canvas.blank(400, 200, gray: gray), annotations: [marked], scale: 1))
            return (84...116).map { Canvas.pixel(picture, 200, $0) }
        }
        #expect(try column(.violet, gray: 0.1).allSatisfy { Canvas.isInk($0) || $0[1] <= 0x59 })
        let light = try column(.white, gray: 1)
        #expect(light.contains { $0[0] < 235 } && light.allSatisfy(Canvas.isBare), "a white arrow shows on white by its shadow alone")
        // An arrow too short for a shaft is its head alone, and one of no length is nothing.
        let short = Annotation(id: 2, kind: .arrow(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 116, y: 100)), style: Style(width: 6))
        let dart = try #require(Composer.render(Canvas.blank(400, 200), annotations: [short], scale: 1))
        #expect(Canvas.isInk(Canvas.pixel(dart, 112, 100)) && thickness(101, in: dart) >= 6 && Canvas.pixel(dart, 88, 100) == Canvas.white)
        let none = Annotation(id: 3, kind: .arrow(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 100)))
        #expect(Canvas.pixel(try #require(Composer.render(Canvas.blank(400, 200), annotations: [none], scale: 1)), 100, 100) == Canvas.white)
    }

    @Test func theNumberOfAStepStandsInTheMiddleOfItsDisc() throws {
        // Where the pixels of the number lie: white ones inside the violet disc.
        func middle(of number: Int, width: CGFloat) throws -> (x: Double, y: Double) {
            let step = Annotation(id: 1, kind: .step(at: CGPoint(x: 100, y: 100), number: number), style: Style(width: width))
            let picture = try #require(Composer.render(Canvas.blank(200, 200), annotations: [step], scale: 2))
            let radius = Int(step.style.badgeRadius * 2) - 3
            var columns: [Int] = [], rows: [Int] = []
            for y in (100 - radius)...(100 + radius) {
                for x in (100 - radius)...(100 + radius) where (x - 100) * (x - 100) + (y - 100) * (y - 100) < radius * radius && Canvas.pixel(picture, x, y)[1] > 220 {
                    columns.append(x)
                    rows.append(y)
                }
            }
            let left = try #require(columns.min()), right = try #require(columns.max()), top = try #require(rows.min()), bottom = try #require(rows.max())
            return (Double(left + right + 1) / 2, Double(top + bottom + 1) / 2)
        }
        // A 1 is narrow and an 8 wide, a 7 heavy at its top and two digits wider still: each
        // stands in the middle by what is drawn of it, at any size.
        for (number, width) in [(1, 3.0), (7, 3), (8, 3), (4, 8), (12, 5), (1, 12)] {
            let middle = try middle(of: number, width: width)
            #expect(abs(middle.x - 100) <= 1 && abs(middle.y - 100) <= 1, "\(number) at width \(width): \(middle)")
        }
    }

    @Test func wordsHaveNoRimAndEverythingDrawnCastsASoftShadow() throws {
        // Light words on a dark ground: nothing around them is lighter than the ground, as a rim would be.
        let words = Annotation(id: 1, kind: .text(at: CGPoint(x: 20, y: 20), "Hi"), style: Style(ink: .black, width: 12))
        let picture = try #require(Composer.render(Canvas.blank(300, 160, gray: 0.9), annotations: [words], scale: 2))
        let frame = words.frame(scale: 2)
        let tones = stride(from: Int(frame.minY) - 4, to: Int(frame.maxY) + 8, by: 2).flatMap { y in
            stride(from: Int(frame.minX) - 4, to: Int(frame.maxX) + 8, by: 2).map { Canvas.pixel(picture, $0, y)[0] }
        }
        #expect(tones.allSatisfy { $0 <= 230 } && tones.contains { $0 < 40 }, "nothing lighter than the ground of 230")
        // Under a line there is a shadow, darker than the ground and not as dark as ink, and it ends soon.
        let line = Annotation(id: 2, kind: .line(from: CGPoint(x: 20, y: 50), to: CGPoint(x: 180, y: 50)), style: Style(ink: .white, width: 4))
        let lifted = try #require(Composer.render(Canvas.blank(200, 100), annotations: [line], scale: 2))
        let under = Canvas.pixel(lifted, 100, 56)[0], far = Canvas.pixel(lifted, 100, 80)
        #expect(under < 245 && under > 140 && far == Canvas.white, "\(under)")
        // What a text marker lays down is ink on paper and casts none.
        let mark = Annotation(id: 3, kind: .highlight(CGRect(x: 20, y: 20, width: 100, height: 30)), style: Style(ink: .amber))
        let marked = try #require(Composer.render(Canvas.blank(200, 100), annotations: [mark], scale: 2))
        #expect(Canvas.pixel(marked, 70, 52) == Canvas.white && Canvas.pixel(marked, 70, 40) != Canvas.white)
    }

    @Test func wordsCanBeUnderlinedStruckThroughAndLeanedOver() throws {
        // Two words with a wide gap: only a line under or through them puts ink into the gap.
        func gap(_ style: Style) throws -> (above: Bool, below: Bool) {
            let words = Annotation(id: 1, kind: .text(at: CGPoint(x: 40, y: 40), "oo        oo"), style: style)
            let picture = try #require(Composer.render(Canvas.blank(900, 200), annotations: [words], scale: 2))
            let frame = words.frame(scale: 2), baseline = Int(40 + Lettering.baseline(style, scale: 2)), x = Int(frame.midX)
            func hasInk(_ rows: ClosedRange<Int>) -> Bool { rows.contains { Canvas.pixel(picture, x, $0)[0] < 60 } }
            return (hasInk(Int(frame.minY)...baseline - 2), hasInk(baseline + 1...Int(frame.maxY)))
        }
        let plain = Style(ink: .black, width: 8)
        #expect(try gap(plain) == (false, false))
        #expect(try gap(Style(ink: .black, width: 8, isUnderlined: true)) == (false, true))
        #expect(try gap(Style(ink: .black, width: 8, isStruck: true)) == (true, false))
        #expect(try gap(Style(ink: .black, width: 8, face: .hand, heft: .light, isUnderlined: true, isStruck: true)) == (true, true))
        // Slanted text comes from a slanted cut where the typeface has one, and is leaned over where it has none.
        for face in Face.allCases {
            let cut = Lettering.cut(Style(face: face, isItalic: true), size: 24)
            #expect(cut.isLeaned != CTFontGetSymbolicTraits(cut.font).contains(.traitItalic), "\(face)")
            #expect(!Lettering.cut(Style(face: face), size: 24).isLeaned)
        }
        // Leaned over, the top of a letter stands further right than its foot.
        func columns(_ style: Style) throws -> (top: Int, foot: Int) {
            let bar = Annotation(id: 1, kind: .text(at: CGPoint(x: 40, y: 40), "l"), style: style)
            let picture = try #require(Composer.render(Canvas.blank(300, 200), annotations: [bar], scale: 2))
            let baseline = Int(40 + Lettering.baseline(style, scale: 2))
            func first(_ y: Int) -> Int { (40...200).first { Canvas.pixel(picture, $0, y)[0] < 60 } ?? 0 }
            // Two rows inside the straight part of the stem, clear of its round ends.
            return (first(baseline - 44), first(baseline - 14))
        }
        let upright = try columns(Style(ink: .black, width: 12, face: .round)), leaned = try columns(Style(ink: .black, width: 12, face: .round, isItalic: true))
        #expect(upright.top == upright.foot && leaned.top > leaned.foot + 2)
    }

    @Test func aColourIsReadOutOfThePicture() throws {
        // A dark picture with one lighter pixel block at its top left.
        let context = try #require(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        context.setFillColor(CGColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1))
        // The context counts from the bottom left: this is the top left of the picture.
        context.fill(CGRect(x: 0, y: 20, width: 10, height: 10))
        let image = try #require(context.makeImage())
        let corner = try #require(Composer.ink(of: image, at: CGPoint(x: 3.7, y: 4.2))), rest = try #require(Composer.ink(of: image, at: CGPoint(x: 39, y: 29)))
        #expect(abs(corner.red - 1) < 0.01 && abs(corner.green - 0.5) < 0.01 && corner.blue < 0.01)
        #expect(abs(rest.red - 0.2) < 0.01 && abs(rest.green - 0.4) < 0.01 && abs(rest.blue - 0.6) < 0.01)
        // The last pixel of the block, and the first one past it.
        #expect(try #require(Composer.ink(of: image, at: CGPoint(x: 9, y: 9))) == corner && Composer.ink(of: image, at: CGPoint(x: 10, y: 9)) == rest)
        #expect(Composer.ink(of: image, at: CGPoint(x: 40, y: 10)) == nil && Composer.ink(of: image, at: CGPoint(x: -1, y: 0)) == nil)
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

    @Test func aHighlightTintsWhatItMarksAndLeavesItReadable() async throws {
        let image = Canvas.text(["Account 4417 2290", "Nothing secret here"])
        let mark = Annotation(id: 1, kind: .highlight(CGRect(x: 30, y: 30, width: 760, height: 110)), style: Style(ink: Ink(red: 1, green: 0.8, blue: 0)))
        let marked = try #require(Composer.render(image, annotations: [mark], scale: 2))
        // The paper under it takes a part of the marker's colour; what lies outside stays white.
        #expect(Canvas.pixel(marked, 40, 40) == [255, 236, 158] && Canvas.pixel(marked, 900, 300) == Canvas.white)
        // The writing under it is still what it was, to the eye and to the reader of text.
        #expect((await TextReader.read(marked)).contains { $0.contains("4417") })
        // On a dark screen it shows as well: it is laid over, not multiplied in.
        let dark = try #require(Composer.render(Canvas.blank(200, 100, gray: 0.1), annotations: [Annotation(id: 1, kind: .highlight(CGRect(x: 0, y: 0, width: 200, height: 100)),
                                                                                                            style: Style(ink: Ink(red: 1, green: 0.8, blue: 0)))], scale: 2))
        let tinted = Canvas.pixel(dark, 100, 50)
        #expect(tinted[0] > 100 && tinted[1] > 80 && tinted[2] < 30, "\(tinted)")
        // It is picked anywhere on it, moved and reshaped like a frame, and a slip of the hand leaves none.
        #expect(mark.isHit(at: CGPoint(x: 400, y: 80), scale: 2) && !mark.isHit(at: CGPoint(x: 400, y: 200), scale: 2) && mark.handles(scale: 2).count == 4)
        #expect(mark.moved(by: CGSize(width: 10, height: 5)).frame(scale: 2) == CGRect(x: 40, y: 35, width: 760, height: 110))
        #expect(mark.reshaped(handle: 2, to: CGPoint(x: 500, y: 100)).kind == .highlight(CGRect(x: 30, y: 30, width: 470, height: 70)))
        #expect(mark.scaled(by: 2).kind == .highlight(CGRect(x: 60, y: 60, width: 1520, height: 220)) && mark.isWorthKeeping(scale: 2))
        #expect(!Annotation(id: 2, kind: .highlight(CGRect(x: 0, y: 0, width: 4, height: 40))).isWorthKeeping(scale: 2))
    }

    @Test func aHighlightLiesUnderWhatIsDrawnWheneverItWasMade() throws {
        // A line first, the marker over it afterwards: the line keeps its colour, and a click on it means the line.
        var sheet = Sheet()
        let line = sheet.add(.line(from: CGPoint(x: 20, y: 50), to: CGPoint(x: 180, y: 50)), style: Style(width: 6))
        let mark = sheet.add(.highlight(CGRect(x: 0, y: 20, width: 200, height: 60)), style: Style(ink: Ink(red: 1, green: 0.8, blue: 0)))
        let image = try #require(Composer.render(Canvas.blank(200, 100), annotations: sheet.annotations, scale: 1))
        #expect(Canvas.isInk(Canvas.pixel(image, 100, 50)), "\(Canvas.pixel(image, 100, 50))")
        #expect(Canvas.pixel(image, 100, 30) == [255, 236, 158])
        #expect(sheet.topmost(at: CGPoint(x: 100, y: 50), scale: 1)?.id == line && sheet.topmost(at: CGPoint(x: 100, y: 30), scale: 1)?.id == mark)
        #expect(sheet.topmost(at: CGPoint(x: 100, y: 95), scale: 1) == nil)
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
        // A part of a picture is a picture of its own; a part that lies outside is none.
        #expect(Composer.crop(image, to: CGRect(x: 250, y: 150, width: 100, height: 100))?.width == 50)
        #expect(Composer.crop(image, to: CGRect(x: 900, y: 900, width: 10, height: 10)) == nil)
    }
}

struct StyleTests {
    @Test func anyColourCanBeMixedAndIsReadBackAsTheSameMix() {
        // Once around the wheel.
        #expect(Ink(hue: 0) == Ink(red: 1, green: 0, blue: 0) && Ink(hue: 1.0 / 3) == Ink(red: 0, green: 1, blue: 0) && Ink(hue: 2.0 / 3) == Ink(red: 0, green: 0, blue: 1))
        #expect(Ink(hue: 1) == Ink(hue: 0) && Ink(hue: 0.5) == Ink(red: 0, green: 1, blue: 1))
        // Less of the colour is grey, less light is black.
        #expect(Ink(hue: 0.3, saturation: 0, brightness: 0.5) == Ink(red: 0.5, green: 0.5, blue: 0.5) && Ink(hue: 0.3, brightness: 0) == Ink(red: 0, green: 0, blue: 0))
        #expect(Ink(hue: 0, saturation: 0.5) == Ink(red: 1, green: 0.5, blue: 0.5))
        // What is out of range is brought back into it.
        #expect(Ink(red: 2, green: -1, blue: 0.5) == Ink(red: 1, green: 0, blue: 0.5) && Ink(hue: 0, saturation: 4, brightness: 4) == Ink(hue: 0))
        // Every colour says how it is mixed, and mixing it that way gives it back.
        for ink in Ink.presets.map(\.ink) + [Ink(red: 0.36, green: 0.42, blue: 0.55), Ink(red: 0.9, green: 0.1, blue: 0.9), Ink(red: 0.2, green: 0.9, blue: 0.1)] {
            let mix = ink.mix, again = Ink(hue: mix.hue, saturation: mix.saturation, brightness: mix.brightness)
            #expect(abs(again.red - ink.red) < 1e-9 && abs(again.green - ink.green) < 1e-9 && abs(again.blue - ink.blue) < 1e-9, "\(ink)")
            #expect((0..<1).contains(mix.hue) && (0...1).contains(mix.saturation) && (0...1).contains(mix.brightness))
        }
        // A grey has no place on the wheel.
        #expect(Ink(red: 0.4, green: 0.4, blue: 0.4).mix == (0, 0, 0.4))
        // The colours that are always at hand have names, and no two are the same.
        #expect(Ink.presets.count == 7 && Set(Ink.presets.map(\.ink)).count == 7 && Ink.presets.allSatisfy { !$0.name.isEmpty })
    }

    @Test func theColoursAtHandShowOnLightAndOnDarkScreens() {
        let page = Ink.white.luminance, dark = Ink(red: 0.12, green: 0.12, blue: 0.13).luminance
        #expect(abs(page - 1) < 1e-9 && Ink(red: 0, green: 0, blue: 0).luminance == 0 && abs(Ink.contrast(page, 0) - 21) < 1e-9 && Ink.contrast(0.3, 0.3) == 1)
        // Violet, red, green and blue stand three to one against a white page and against a dark screen alike.
        for ink in [Ink.violet, .red, .green, .blue] {
            #expect(Ink.contrast(ink.luminance, page) >= 3 && Ink.contrast(ink.luminance, dark) >= 3, "\(ink)")
        }
        // Amber is the marker's colour and for dark screens, black for light ones, white for dark ones.
        #expect(Ink.contrast(Ink.amber.luminance, dark) >= 7 && Ink.contrast(Ink.black.luminance, page) >= 15 && Ink.contrast(Ink.white.luminance, dark) >= 15)
    }

    @Test func drawingStartsWithAColourThatShowsOnThePicture() throws {
        func ground(red: CGFloat, green: CGFloat, blue: CGFloat, patch: CGFloat? = nil) throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
            if let patch {
                context.setFillColor(CGColor(srgbRed: patch, green: patch, blue: patch, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 240, height: 48))
            }
            return try #require(context.makeImage())
        }
        // The app's own colour wherever it shows: on a white page, a light window, a dark one.
        #expect(Composer.startingInk(for: Canvas.blank(240, 160)) == .violet && Composer.startingInk(for: Canvas.blank(240, 160, gray: 0.93)) == .violet)
        #expect(Composer.startingInk(for: Canvas.blank(240, 160, gray: 0.12)) == .violet && Composer.startingInk(for: Canvas.blank(240, 160, gray: 0)) == .violet)
        // A part of the picture where it does not show takes nothing from that.
        #expect(try Composer.startingInk(for: ground(red: 1, green: 1, blue: 1, patch: 0.5)) == .violet)
        // On a ground of its own tone it would be lost: there the first of the colours that show takes its place.
        #expect(try Composer.startingInk(for: ground(red: 0x7B / 255, green: 0x42 / 255, blue: 0xBC / 255)) == .amber)
        #expect(try Composer.startingInk(for: ground(red: 0.85, green: 0.2, blue: 0.18)) == .black)
        #expect(Composer.startingInk(for: Canvas.blank(240, 160, gray: 0.5)) == .black)
        // Mostly a mid tone with some white: still the one that shows on most of it.
        #expect(try Composer.startingInk(for: ground(red: 0.5, green: 0.5, blue: 0.5, patch: 1)) == .black)
    }

    @Test func everyTypefaceIsAFontInEveryWeight() {
        for face in Face.allCases {
            for heft in Heft.allCases {
                let font = Lettering.font(Style(face: face, heft: heft), size: 24)
                #expect(CTFontGetSize(font) == 24 && CTFontGetAscent(font) > 0, "\(face) \(heft)")
            }
            #expect(Lettering.offers(.regular, in: face) && !face.title.isEmpty)
            // A line is high enough for the letters, and the baseline lies inside it.
            let style = Style(face: face), height = Lettering.lineHeight(style, scale: 2), baseline = Lettering.baseline(style, scale: 2)
            #expect(height >= style.textSize * 2 * 1.3 && baseline > 0 && baseline < height, "\(face)")
        }
        // The system's own typeface has all three weights, and they are three different cuts.
        let cuts = Set(Heft.allCases.map { CTFontCopyPostScriptName(Lettering.font(Style(heft: $0), size: 24)) as String })
        #expect(cuts.count == 3 && Lettering.offers(.light, in: .sans) && Lettering.offers(.bold, in: .sans))
        // The style keeps its width within the slider's range, however it is set.
        var style = Style(face: .mono, heft: .light, isItalic: true)
        style.width = 99
        #expect(style.width == 12 && style.face == .mono && style.heft == .light && style.isItalic)
    }
}

struct AnnotationTests {
    @Test func aClickMeansTheLineItselfSoThatWhatLiesInsideAFrameCanBeReached() {
        let box = Annotation(id: 1, kind: .box(CGRect(x: 100, y: 100, width: 200, height: 100)))
        #expect(box.isHit(at: CGPoint(x: 100, y: 150), scale: 1) && box.isHit(at: CGPoint(x: 200, y: 203), scale: 1))
        #expect(!box.isHit(at: CGPoint(x: 200, y: 150), scale: 1) && !box.isHit(at: CGPoint(x: 320, y: 150), scale: 1))
        let ring = Annotation(id: 2, kind: .ellipse(CGRect(x: 100, y: 100, width: 200, height: 100)))
        #expect(ring.isHit(at: CGPoint(x: 100, y: 150), scale: 1) && ring.isHit(at: CGPoint(x: 200, y: 100), scale: 1))
        #expect(!ring.isHit(at: CGPoint(x: 200, y: 150), scale: 1) && !ring.isHit(at: CGPoint(x: 102, y: 102), scale: 1))
        let arrow = Annotation(id: 3, kind: .arrow(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 100)))
        #expect(arrow.isHit(at: CGPoint(x: 50, y: 52), scale: 1) && !arrow.isHit(at: CGPoint(x: 80, y: 20), scale: 1) && !arrow.isHit(at: CGPoint(x: 120, y: 120), scale: 1))
        // Filled things are picked anywhere on them; a thicker line is easier to hit.
        #expect(Annotation(id: 4, kind: .redaction(CGRect(x: 0, y: 0, width: 50, height: 50))).isHit(at: CGPoint(x: 25, y: 25), scale: 1))
        #expect(Annotation(id: 5, kind: .step(at: CGPoint(x: 50, y: 50), number: 1)).isHit(at: CGPoint(x: 55, y: 55), scale: 1))
        let fat = Annotation(id: 6, kind: .line(from: .zero, to: CGPoint(x: 100, y: 0)), style: Style(width: 12))
        #expect(fat.isHit(at: CGPoint(x: 50, y: 6), scale: 1) && !Annotation(id: 7, kind: .line(from: .zero, to: CGPoint(x: 100, y: 0))).isHit(at: CGPoint(x: 50, y: 6), scale: 1))
    }

    @Test func handlesReshapeAndTheOppositeCornerStaysPut() {
        let box = Annotation(id: 1, kind: .box(CGRect(x: 100, y: 100, width: 200, height: 100)))
        #expect(box.handles(scale: 1) == [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 100, y: 200)])
        #expect(box.reshaped(handle: 2, to: CGPoint(x: 400, y: 260)).kind == .box(CGRect(x: 100, y: 100, width: 300, height: 160)))
        // Dragged across the corner it holds on to, it turns inside out and stays a rectangle.
        #expect(box.reshaped(handle: 0, to: CGPoint(x: 350, y: 250)).kind == .box(CGRect(x: 300, y: 200, width: 50, height: 50)))
        let arrow = Annotation(id: 2, kind: .arrow(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 110, y: 70)))
        #expect(arrow.handles(scale: 1) == [CGPoint(x: 10, y: 20), CGPoint(x: 110, y: 70)])
        #expect(arrow.reshaped(handle: 1, to: CGPoint(x: 200, y: 20)).kind == .arrow(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 200, y: 20)))
        // A badge and text are moved, not reshaped.
        let step = Annotation(id: 3, kind: .step(at: CGPoint(x: 50, y: 50), number: 2))
        #expect(step.handles(scale: 1).isEmpty && step.reshaped(handle: 0, to: .zero) == step)
    }

    @Test func annotationsCanBeMovedScaledAndMeasured() {
        let arrow = Annotation(id: 1, kind: .arrow(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 110, y: 70)))
        #expect(arrow.moved(by: CGSize(width: 5, height: -5)).kind == .arrow(from: CGPoint(x: 15, y: 15), to: CGPoint(x: 115, y: 65)))
        #expect(arrow.scaled(by: 0.5).kind == .arrow(from: CGPoint(x: 5, y: 10), to: CGPoint(x: 55, y: 35)))
        #expect(arrow.frame(scale: 1) == CGRect(x: 10, y: 20, width: 100, height: 50))
        // A box that was dragged from the bottom right is still a box.
        let box = Annotation(id: 2, kind: .box(CGRect(x: 100, y: 100, width: -40, height: -20)))
        #expect(box.frame(scale: 2) == CGRect(x: 60, y: 80, width: 40, height: 20) && box.scaled(by: 2).kind == .box(CGRect(x: 120, y: 160, width: 80, height: 40)))
        let step = Annotation(id: 3, kind: .step(at: CGPoint(x: 50, y: 50), number: 2))
        #expect(step.frame(scale: 2) == CGRect(x: 24, y: 24, width: 52, height: 52) && step.scaled(by: 2).kind == .step(at: CGPoint(x: 100, y: 100), number: 2))
        // A slip of the hand is not worth keeping; a badge always is, empty text never.
        #expect(!Annotation(id: 4, kind: .line(from: .zero, to: CGPoint(x: 3, y: 2))).isWorthKeeping(scale: 1) && arrow.isWorthKeeping(scale: 1))
        #expect(step.isWorthKeeping(scale: 1) && !Annotation(id: 5, kind: .text(at: .zero, "  ")).isWorthKeeping(scale: 1))
        #expect(!Annotation(id: 6, kind: .box(CGRect(x: 0, y: 0, width: 200, height: 2))).isWorthKeeping(scale: 1))
    }
}

struct SheetTests {
    @Test func everyChangeCanBeTakenBackAndBroughtBack() {
        var sheet = Sheet()
        #expect(!sheet.canUndo && !sheet.canRedo && sheet.nextStep == 1)
        let box = sheet.add(.box(CGRect(x: 0, y: 0, width: 100, height: 50)), style: Style())
        let step = sheet.add(.step(at: CGPoint(x: 10, y: 10), number: sheet.nextStep), style: Style(ink: .red, width: 5))
        #expect(sheet.annotations.map(\.id) == [box, step] && sheet.nextStep == 2 && sheet.annotation(step)?.style.ink == .red)
        sheet.undo()
        #expect(sheet.annotations.map(\.id) == [box] && sheet.canRedo)
        sheet.redo()
        #expect(sheet.annotations.count == 2 && !sheet.canRedo)
        sheet.remove(box)
        #expect(sheet.annotations.map(\.id) == [step])
        sheet.undo()
        #expect(sheet.annotations.count == 2)
        // Something new closes the way forward.
        sheet.undo()
        sheet.add(.line(from: .zero, to: CGPoint(x: 9, y: 9)), style: Style())
        #expect(!sheet.canRedo)
        // Taking away what is not there, or changing nothing, is no step.
        let steps = sheet
        sheet.remove(999)
        sheet.replace(sheet.annotations[0])
        #expect(sheet == steps)
    }

    @Test func aDragIsOneStepHoweverManyMovesItTakes() throws {
        var sheet = Sheet()
        let id = sheet.add(.box(CGRect(x: 0, y: 0, width: 100, height: 50)), style: Style())
        let original = try #require(sheet.annotation(id))
        for step in 1...20 { sheet.replace(original.moved(by: CGSize(width: step * 5, height: 0)), isContinuing: true) }
        sheet.settle()
        #expect(sheet.annotation(id)?.frame(scale: 1).minX == 100)
        sheet.undo()
        #expect(sheet.annotation(id) == original, "one step back undoes the whole drag")
        sheet.redo()
        // The next drag is a step of its own.
        let moved = try #require(sheet.annotation(id))
        sheet.replace(moved.moved(by: CGSize(width: 0, height: 30)), isContinuing: true)
        sheet.settle()
        sheet.undo()
        #expect(sheet.annotation(id) == moved)
    }

    @Test func aClickPicksWhatLiesOnTop() {
        var sheet = Sheet()
        let under = sheet.add(.redaction(CGRect(x: 0, y: 0, width: 200, height: 200)), style: Style())
        let over = sheet.add(.step(at: CGPoint(x: 100, y: 100), number: 1), style: Style())
        #expect(sheet.topmost(at: CGPoint(x: 100, y: 100), scale: 1)?.id == over && sheet.topmost(at: CGPoint(x: 20, y: 20), scale: 1)?.id == under)
        #expect(sheet.topmost(at: CGPoint(x: 500, y: 500), scale: 1) == nil)
    }
}

struct SnapTests {
    private let others = [CGRect(x: 100, y: 100, width: 200, height: 100), CGRect(x: 0, y: 0, width: 800, height: 600)]

    @Test func whatIsMovedFallsIntoLineWithWhatIsThere() {
        // Its left edge is three pixels off another one's left edge: it is pulled onto it.
        let nudge = Snap.nudge(for: CGRect(x: 103, y: 311, width: 80, height: 40), among: others, within: 6)
        #expect(nudge.offset == CGSize(width: -3, height: 0) && nudge.guides == [Snap.Guide(isVertical: true, position: 100)])
        // Middles line up as well, and both directions at once.
        let centered = Snap.nudge(for: CGRect(x: 158, y: 127, width: 80, height: 40), among: others, within: 6)
        #expect(centered.offset == CGSize(width: 2, height: 3))
        #expect(centered.guides == [Snap.Guide(isVertical: true, position: 200), Snap.Guide(isVertical: false, position: 150)])
        // The middle of the picture counts like any other line.
        #expect(Snap.nudge(for: CGRect(x: 362, y: 20, width: 80, height: 40), among: others, within: 6).offset.width == -2)
        // Out of reach, nothing pulls.
        let free = Snap.nudge(for: CGRect(x: 420, y: 330, width: 81, height: 37), among: others, within: 6)
        #expect(free.offset == .zero && free.guides.isEmpty)
        // Of two lines in reach, the nearer one wins.
        #expect(Snap.nudge(for: CGRect(x: 95, y: 400, width: 10, height: 10), among: others, within: 6).offset.width == 0)
    }

    @Test func aPointThatIsDraggedSettlesOnEdgesToo() {
        let settled = Snap.settle(CGPoint(x: 298, y: 204), among: others, within: 6)
        #expect(settled.point == CGPoint(x: 300, y: 200) && settled.guides.count == 2)
        #expect(Snap.settle(CGPoint(x: 450, y: 420), among: others, within: 6).point == CGPoint(x: 450, y: 420))
        #expect(Snap.settle(CGPoint(x: 298, y: 204), among: [], within: 6).guides.isEmpty)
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

@Suite(.serialized)
struct RecorderTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let noon = Date(timeIntervalSince1970: 1_797_768_612)

    /// A picture as a display sends it: stamped on the clock of this Mac, and marked as whole or not.
    private func frame(_ width: Int, _ height: Int, at time: CMTime, shade: Int = 0, status: SCFrameStatus = .complete) throws -> CMSampleBuffer {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &pixels)
        let buffer = try #require(pixels)
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), Int32(40 + shade * 6), CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60), presentationTimeStamp: time, decodeTimeStamp: .invalid), sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: try #require(format), sampleTiming: &timing, sampleBufferOut: &sample)
        let result = try #require(sample), attachments = try #require(CMSampleBufferGetSampleAttachmentsArray(result, createIfNecessary: true))
        let entry = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(entry, Unmanaged.passUnretained(SCStreamFrameInfo.status.rawValue as CFString).toOpaque(), Unmanaged.passUnretained(NSNumber(value: status.rawValue)).toOpaque())
        return result
    }

    /// A stretch of sound as a display's stream sends it: 48 kHz, two channels, floating point.
    private func sound(at time: CMTime, frames: Int = 4_800) throws -> CMSampleBuffer {
        var layout = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                 mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &layout, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        // A quiet tone, so that there is something to encode.
        var samples = [Float32](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let value = Float32(sin(Double(frame) * 2 * .pi * 440 / 48_000) * 0.2)
            samples[frame * 2] = value
            samples[frame * 2 + 1] = value
        }
        var block: CMBlockBuffer?
        let bytes = samples.count * MemoryLayout<Float32>.size
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                           flags: 0, blockBufferOut: &block)
        let data = try #require(block)
        try samples.withUnsafeBytes { raw in
            guard CMBlockBufferReplaceDataBytes(with: try #require(raw.baseAddress), blockBuffer: data, offsetIntoDestination: 0, dataLength: bytes) == noErr else { throw CocoaError(.fileWriteUnknown) }
        }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: data, formatDescription: try #require(format), sampleCount: frames,
                                                             presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample)
        return try #require(sample)
    }

    @Test func aMovieTakesTheSoundOfTheMacAndPlaysWithoutItToo() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let start = CMClockGetTime(CMClockGetHostTimeClock()) - CMTime(value: 1, timescale: 1)
        for (name, hasSoundToTake) in [("loud.mp4", true), ("silent.mp4", false)] {
            let url = folder.appending(path: name), tape = try ScreenTape(url: url, width: 640, height: 360, hasSound: true, onEnd: {})
            try tape.open()
            // Sound from before the first picture has nothing to go with, and is let go.
            if hasSoundToTake { tape.take(try sound(at: start - CMTime(value: 1, timescale: 10)), of: .audio) }
            for index in 0..<10 {
                tape.take(try frame(640, 360, at: start + CMTime(value: Int64(index), timescale: 10), shade: index), of: .screen)
                if hasSoundToTake { tape.take(try sound(at: start + CMTime(value: Int64(index), timescale: 10)), of: .audio) }
                try await Task.sleep(for: .milliseconds(4))
            }
            // A Mac that plays nothing while it is recorded still gets its movie.
            let seconds = try #require(await tape.stop(), "\(name)")
            let asset = AVURLAsset(url: url), pictures = try await asset.loadTracks(withMediaType: .video)
            #expect(seconds >= 0.9 && pictures.count == 1, "\(name)")
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard hasSoundToTake else { continue }
            let track = try #require(tracks.first), length = try await track.load(.timeRange).duration.seconds
            #expect(length > 0.8 && length < 1.3, "about the second of sound that went with the pictures, not \(length)")
            let formats = try await track.load(.formatDescriptions)
            #expect(formats.first.map { CMFormatDescriptionGetMediaSubType($0) } == kAudioFormatMPEG4AAC)
        }
        try? FileManager.default.removeItem(at: folder)
    }

    @Test(arguments: [[3440, 1440], [3024, 1964], [4096, 2304], [1512, 982]])
    func thisMacWritesAMovieOfTheSizeOfARealDisplay(size: [Int]) async throws {
        // An ultrawide, the built-in display of a MacBook Pro at its own sharpness, the largest
        // a movie may be, and a display at one pixel per point: the encoder has to take them all.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "display-\(size[0])x\(size[1]).mp4"), tape = try ScreenTape(url: url, width: size[0], height: size[1], hasSound: false, onEnd: {})
        try tape.open()
        let start = CMClockGetTime(CMClockGetHostTimeClock()) - CMTime(value: 1, timescale: 2)
        for index in 0..<4 {
            tape.take(try frame(size[0], size[1], at: start + CMTime(value: Int64(index), timescale: 10), shade: index * 8), of: .screen)
            try await Task.sleep(for: .milliseconds(30))
        }
        let seconds = try #require(await tape.stop(), "the encoder did not take \(size[0]) by \(size[1])")
        let asset = AVURLAsset(url: url), video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let written = try await video.load(.naturalSize)
        #expect(written == CGSize(width: size[0], height: size[1]) && seconds > 0.4)
        try? FileManager.default.removeItem(at: url)
    }

    @Test func aMovieIsNoLargerThanEveryMacCanWrite() {
        #expect(Movie.size(for: CGSize(width: 3440, height: 1440)) == (3440, 1440) && Movie.size(for: CGSize(width: 3024, height: 1964)) == (3024, 1964))
        // A display with more pixels than the encoder takes is recorded smaller, in its own proportions.
        #expect(Movie.size(for: CGSize(width: 5120, height: 2880)) == (4096, 2304) && Movie.size(for: CGSize(width: 1000, height: 3000)) == (768, 2304))
        // The format wants even sides.
        #expect(Movie.size(for: CGSize(width: 1281, height: 721)) == (1280, 720) && Movie.size(for: .zero) == (2, 2))
        #expect(Movie.bitRate(width: 3440, height: 1440) == 14_860_800 && Movie.bitRate(width: 320, height: 200) == 2_000_000)
        #expect(Movie.clock(0) == "0:00" && Movie.clock(42.9) == "0:42" && Movie.clock(725) == "12:05" && Movie.clock(3729) == "1:02:09" && Movie.clock(-3) == "0:00")
    }

    @Test func recordingsAreNamedByTheirMomentAndNeverShareAName() throws {
        let first = try Export.movie(in: folder, at: noon)
        #expect(first.lastPathComponent.hasPrefix("Recording 2026-12-20 at ") && first.pathExtension == "mp4")
        // Two displays recorded in the same second: the first name is spoken for before its file exists.
        let second = try Export.movie(in: folder, at: noon, besides: [first])
        #expect(second.lastPathComponent == first.deletingPathExtension().lastPathComponent + " 2.mp4")
        try Data().write(to: first)
        #expect(try Export.movie(in: folder, at: noon).lastPathComponent == second.lastPathComponent)
        try Data().write(to: second)
        let later = try Export.movie(in: folder, at: noon.addingTimeInterval(90))
        try Data().write(to: later)
        #expect(Export.recordings(in: folder).map(\.lastPathComponent) == [later, second, first].map(\.lastPathComponent))
        // Pictures and movies share the folder and stay apart in their lists.
        #expect(Export.recent(in: folder).isEmpty && Export.recordings(in: folder, limit: 1).count == 1)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func picturesBecomeAMovieThatPlays() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "movie.mp4")
        let tape = try ScreenTape(url: url, width: 1280, height: 720, hasSound: false, onEnd: {})
        try tape.open()
        // Thirty pictures from the half second that just passed, one sixtieth apart.
        let start = CMClockGetTime(CMClockGetHostTimeClock()) - CMTime(value: 30, timescale: 60)
        for index in 0..<30 {
            tape.take(try frame(1280, 720, at: start + CMTime(value: Int64(index), timescale: 60), shade: index), of: .screen)
            try await Task.sleep(for: .milliseconds(4))
        }
        // A screen that stands still sends frames without a picture: they are not written.
        tape.take(try frame(1280, 720, at: start + CMTime(value: 31, timescale: 60), status: .idle), of: .screen)
        let seconds = try #require(await tape.stop())
        #expect(seconds >= 0.49 && seconds < 5, "the last picture lasts until the stop")

        let asset = AVURLAsset(url: url), video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await video.load(.naturalSize), length = try await asset.load(.duration).seconds
        #expect(size == CGSize(width: 1280, height: 720) && abs(length - seconds) < 0.1)
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        // Counted by what the buffers hold: a reader also hands out markers that hold nothing.
        var pictures = 0
        while let sample = output.copyNextSampleBuffer() { pictures += CMSampleBufferGetNumSamples(sample) }
        #expect(pictures == 30)
        #expect(await tape.stop() == nil, "a recording ends once")
        // What the list shows of it: its length and a small picture out of it.
        let reel = try #require(await Export.reel(of: url, side: 264)), poster = try #require(reel.poster)
        #expect(abs(reel.seconds - length) < 0.01 && poster.width == 264 && abs(poster.height - 148) <= 1)
        #expect(await Export.reel(of: folder.appending(path: "gone.mp4"), side: 264) == nil)

        // Not one picture: there is no movie, and no file is left behind.
        let nothing = folder.appending(path: "nothing.mp4"), empty = try ScreenTape(url: nothing, width: 640, height: 360, hasSound: true, onEnd: {})
        try empty.open()
        #expect(await empty.stop() == nil && !FileManager.default.fileExists(atPath: nothing.path))
        try? FileManager.default.removeItem(at: folder)
    }
}
