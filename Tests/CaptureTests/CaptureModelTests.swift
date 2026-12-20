import CoreGraphics
import Foundation
import Testing
@testable import Capture
@testable import CaptureCore
@testable import ModuleKit

private func picture(_ width: Int = 320, _ height: Int = 200) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 0.4, green: 0.5, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

/// A screen that exists only here.
private final class Studio: Shooting, @unchecked Sendable {
    private let lock = NSLock()
    private var taken: [Target] = []
    private var asked = 0
    var allowed = true
    var handsOver = true
    var open = [WindowInfo(id: 7, frame: CGRect(x: 0, y: 0, width: 800, height: 600), title: "Notes", app: "Editor")]

    var targets: [Target] { lock.withLock { taken } }
    var requests: Int { lock.withLock { asked } }

    var isAllowed: Bool { allowed }
    func askForAccess() { lock.withLock { asked += 1 } }
    func windows() async -> [WindowInfo] { open }
    func capture(_ target: Target) async -> Shot? {
        lock.withLock { taken.append(target) }
        return handsOver ? Shot(image: picture(), scale: 2) : nil
    }
}

/// Everything else Capture would touch, written down instead of done.
@MainActor
private final class Bench {
    let studio = Studio()
    let folder = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    var choice: Target? = .area(CGRect(x: 10, y: 20, width: 300, height: 200), on: 1)
    var picks: [(Picker.Mode, [WindowInfo])] = []
    var lines = ["First line", "Second line"]
    var images: [Data] = []
    var texts: [String] = []
    var revealed: [URL] = []
    var edited: [URL] = []
    var pinned: [URL] = []
    var taken = 0
    var closers: [URL: @MainActor () -> Void] = [:]
    var order: [String] = []

    var world: CaptureModel.World {
        var world = CaptureModel.World(shooter: studio)
        world.folder = folder
        world.now = { Date(timeIntervalSince1970: 1_797_768_612) }
        world.pick = { mode, windows in
            self.order.append("pick")
            self.picks.append((mode, windows))
            return self.choice
        }
        world.screenUnderPointer = { 42 }
        world.read = { _ in await MainActor.run { self.lines } }
        world.copyImage = { self.images.append($0) }
        world.copyText = { self.texts.append($0) }
        world.reveal = { self.revealed.append($0) }
        world.edit = { url, _ in self.edited.append(url) }
        world.pin = { url, onClose in
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            self.pinned.append(url)
            self.closers[url] = onClose
            return { self.taken += 1 }
        }
        return world
    }
}

@MainActor
@Suite(.serialized)
struct CaptureModelTests {
    private func model(_ bench: Bench) -> (CaptureModel, ModuleContext, ModuleHost) {
        let host = ModuleHost(root: .off)
        host.onDismiss = { bench.order.append("dismiss") }
        host.onFlash = { bench.order.append("flash") }
        let context = ModuleContext(host: host, directory: bench.folder, pulse: Pulse())
        return (CaptureModel(context: context, world: bench.world), context, host)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func anAreaIsPickedCapturedSavedAndCopied() async {
        let bench = Bench(), (model, context, _) = model(bench)
        model.shoot(.area)
        await settle { model.recent.count == 1 }
        // The panel goes first, then the frame is drawn, then the result is announced.
        #expect(bench.order == ["dismiss", "pick", "flash"])
        #expect(bench.studio.targets == [.area(CGRect(x: 10, y: 20, width: 300, height: 200), on: 1)])
        #expect(model.recent.map(\.url.lastPathComponent) == ["Capture 2026-12-20 at \(hour).10.12.png"] && model.recent[0].preview != nil)
        #expect(bench.images.count == 1 && bench.images[0].starts(with: [0x89, 0x50, 0x4E, 0x47]))
        // Nothing lingers once the capture is done.
        #expect(!model.isBusy && context.isClear && model.states.isEmpty)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    /// The hour of the fixed moment in whatever time zone the tests run in.
    private var hour: String {
        String(format: "%02d", Calendar.current.component(.hour, from: Date(timeIntervalSince1970: 1_797_768_612)))
    }

    @Test func aWindowIsChosenFromTheOnesOnScreenAndAScreenNeedsNoChoice() async {
        let bench = Bench(), (model, _, _) = model(bench)
        bench.choice = .window(7)
        model.shoot(.window)
        await settle { model.recent.count == 1 }
        #expect(bench.picks.count == 1 && bench.picks[0].0 == .window && bench.picks[0].1.map(\.id) == [7])
        #expect(bench.studio.targets == [.window(7)])

        model.shoot(.screen)
        await settle { bench.studio.targets.count == 2 }
        #expect(bench.studio.targets.last == .display(42) && bench.picks.count == 1)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    @Test func backingOutOrARefusalLeavesNothingBehind() async {
        let bench = Bench(), (model, _, _) = model(bench)
        bench.choice = nil
        model.shoot(.area)
        await settle { !model.isBusy && bench.picks.count == 1 }
        #expect(bench.studio.targets.isEmpty && model.notice == nil && bench.images.isEmpty)

        bench.choice = .display(1)
        bench.studio.handsOver = false
        model.shoot(.area)
        await settle { model.notice != nil }
        #expect(model.headline.title == "macOS did not hand over the picture." && model.headline.isAlert && model.recent.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: bench.folder.path))
    }

    @Test func withoutPermissionMacOSIsAskedAndNothingElseHappens() {
        let bench = Bench(), (model, _, _) = model(bench)
        bench.studio.allowed = false
        #expect(model.headline.title == "Capture needs your say.")
        model.shoot(.area)
        #expect(bench.studio.requests == 1 && bench.order.isEmpty && model.headline.title == "Capture needs Screen Recording.")
    }

    @Test func textInAFrameIsReadAndCopiedNotSaved() async {
        let bench = Bench(), (model, _, _) = model(bench)
        model.shoot(.text)
        await settle { !bench.texts.isEmpty }
        #expect(bench.texts == ["First line\nSecond line"] && bench.picks[0].0 == .area)
        await settle { model.notice != nil }
        #expect(model.headline == Headline(title: "2 lines copied.", detail: "First line"))
        #expect(model.recent.isEmpty && bench.images.isEmpty && !FileManager.default.fileExists(atPath: bench.folder.path))

        bench.lines = []
        model.shoot(.text)
        await settle { model.headline.isAlert }
        #expect(model.headline.title == "No text in that frame." && bench.texts.count == 1)
    }

    @Test func aTimedCaptureWaitsAndCanBeCalledOff() async {
        let bench = Bench(), (model, context, _) = model(bench)
        model.shoot(.screen, after: 5)
        #expect(bench.order == ["dismiss"] && bench.studio.targets.isEmpty && !context.isClear)
        model.stop()
        #expect(context.isClear)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.studio.targets.isEmpty)
    }

    @Test func capturesCanBeCopiedEditedPinnedAndThrownAway() async throws {
        let bench = Bench(), (model, context, _) = model(bench)
        model.shoot(.screen)
        await settle { model.recent.count == 1 }
        let item = try #require(model.recent.first)

        model.copy(item)
        #expect(bench.images.count == 2 && model.headline.title == "Copied.")
        model.edit(item)
        model.reveal(item)
        #expect(bench.edited == [item.url] && bench.revealed == [item.url] && bench.order.last == "dismiss")

        // A pin is a window that stays, so it shows up in what the module holds.
        model.togglePin(item)
        #expect(model.isPinned(item) && model.states.map(\.title) == ["1 pin"] && context.notes == ["Keeps a capture pinned on screen"])
        model.togglePin(item)
        #expect(!model.isPinned(item) && bench.taken == 1 && model.states.isEmpty && context.notes.isEmpty)
        // Taken down by the user on the pin itself: nothing left to close.
        model.togglePin(item)
        bench.closers[item.url]?()
        #expect(model.pinned == 0 && bench.taken == 1 && context.notes.isEmpty)
        // Switching the module off takes every pin down.
        model.togglePin(item)
        model.stop()
        #expect(bench.taken == 2 && model.pinned == 0)

        // Thrown away, or gone behind the app's back.
        model.togglePin(item)
        model.trash(item)
        await settle { model.recent.isEmpty }
        #expect(!FileManager.default.fileExists(atPath: item.url.path) && model.pinned == 0)
        model.copy(item)
        #expect(model.headline.title == "That capture is gone.")
        model.togglePin(item)
        #expect(model.pinned == 0)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    @Test func thePaletteOffersEveryKindOfCapture() async throws {
        let bench = Bench(), (model, _, _) = model(bench)
        #expect(model.commands(matching: "").map(\.id) == ["capture.area", "capture.window", "capture.screen", "capture.screen.5", "capture.text"])
        try #require(model.commands(matching: "").first { $0.id == "capture.screen" }).run()
        await settle { model.recent.count == 1 }
        model.togglePin(model.recent[0])
        try #require(model.commands(matching: "").first { $0.id == "capture.unpin" }).run()
        #expect(model.pinned == 0 && !model.isSearchable)
        try? FileManager.default.removeItem(at: bench.folder)
    }
}

@MainActor
struct EditorModelTests {
    private func editor() throws -> EditorModel {
        try #require(EditorModel(shot: Shot(image: picture(800, 600), scale: 2)))
    }

    @Test func everyToolLeavesItsOwnMark() throws {
        let model = try editor()
        model.tool = .arrow
        model.draw(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 100), isDone: false)
        #expect(model.annotations.isEmpty, "nothing is kept before the pointer is let go")
        model.draw(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 100), isDone: true)
        model.tool = .box
        model.draw(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 200, y: 200), isDone: true)
        model.tool = .hide
        model.draw(from: CGPoint(x: 400, y: 100), to: CGPoint(x: 600, y: 160), isDone: true)
        model.tool = .step
        model.draw(from: CGPoint(x: 50, y: 400), to: CGPoint(x: 50, y: 400), isDone: true)
        model.draw(from: CGPoint(x: 90, y: 400), to: CGPoint(x: 90, y: 400), isDone: true)
        model.tool = .note
        model.draw(from: .zero, to: CGPoint(x: 500, y: 500), isDone: true)
        model.noteText = "  Look here "
        model.draw(from: .zero, to: CGPoint(x: 500, y: 540), isDone: true)
        #expect(model.annotations.map(\.kind) == [
            .arrow(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 100)),
            .box(CGRect(x: 200, y: 200, width: 100, height: 100)),
            .redaction(CGRect(x: 400, y: 100, width: 200, height: 60)),
            .step(at: CGPoint(x: 50, y: 400), number: 1), .step(at: CGPoint(x: 90, y: 400), number: 2),
            .note(at: CGPoint(x: 500, y: 500), text: "Note"), .note(at: CGPoint(x: 500, y: 540), text: "  Look here "),
        ])
        #expect(Set(model.annotations.map(\.id)).count == 7)

        // A slip of the hand draws nothing.
        model.tool = .arrow
        model.draw(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 14, y: 12), isDone: true)
        #expect(model.annotations.count == 7)
        model.undo()
        model.undo()
        #expect(model.annotations.count == 5)
        // The next step counts on from what is left.
        model.tool = .step
        model.draw(from: .zero, to: CGPoint(x: 130, y: 400), isDone: true)
        #expect(model.annotations.last?.kind == .step(at: CGPoint(x: 130, y: 400), number: 3))
    }

    @Test func aPointOnTheShownPictureLandsOnTheCaptureWithAndWithoutAFrame() throws {
        let model = try editor()
        #expect(model.place(CGPoint(x: 0.5, y: 0.5)) == CGPoint(x: 400, y: 300) && model.place(CGPoint(x: 1, y: 1)) == CGPoint(x: 800, y: 600))
        // With the frame on, the capture sits inside a margin; the same spot on it is the same pixel.
        model.isDressed = true
        #expect(model.preview.width == 1024 && model.preview.height == 824)
        let spot = model.place(CGPoint(x: 512.0 / 1024, y: 412.0 / 824))
        #expect(abs(spot.x - 400) < 0.01 && abs(spot.y - 300) < 0.01)
        // The margin itself belongs to no pixel of the capture: it lands on the edge.
        #expect(model.place(.zero) == .zero)
        let full = try #require(model.rendered())
        #expect(full.width == 800 + 224 && full.height == 600 + 224)
    }

    @Test func aLargeCaptureIsEditedOnASmallerCopyAndSavedAtFullSize() throws {
        let model = try #require(EditorModel(shot: Shot(image: picture(5120, 2880), scale: 2)))
        #expect(model.preview.width == 1800 && model.density < 1)
        model.tool = .box
        model.draw(from: CGPoint(x: 1000, y: 1000), to: CGPoint(x: 3000, y: 2000), isDone: true)
        #expect(model.annotations[0].kind == .box(CGRect(x: 1000, y: 1000, width: 2000, height: 1000)))
        #expect(try #require(model.rendered()).width == 5120)
        #expect(model.place(CGPoint(x: 0.5, y: 0.5)).x == 2560)
    }
}
