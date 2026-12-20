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
    var displays = [DisplayChoice(id: 1, name: "Built-in"), DisplayChoice(id: 2, name: "Wide")]
    /// What the user does on the stage, given what they captured.
    var decision: (Shot) -> Stage.Outcome? = { .save($0) }
    var stages: [(frozen: [CGDirectDisplayID], start: Stage.Start, windows: [CGWindowID], isQuick: Bool)] = []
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
        world.displays = { self.displays }
        world.displayUnderPointer = { 2 }
        world.stage = { frozen, start, windows, isQuick in
            self.order.append("stage")
            self.stages.append((frozen.map(\.display).sorted(), start, windows.map(\.id), isQuick))
            return frozen.first.flatMap { self.decision($0.shot) }
        }
        world.edit = { url in
            self.edited.append(url)
            return self.decision(Shot(image: picture(), scale: 2))
        }
        world.read = { _ in await MainActor.run { self.lines } }
        world.copyImage = { self.images.append($0) }
        world.copyText = { self.texts.append($0) }
        world.reveal = { self.revealed.append($0) }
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
    private func model(_ bench: Bench) -> (CaptureModel, ModuleContext) {
        let host = ModuleHost(root: .off)
        host.onDismiss = { bench.order.append("dismiss") }
        host.onFlash = { bench.order.append("flash") }
        let context = ModuleContext(host: host, directory: bench.folder, pulse: Pulse())
        return (CaptureModel(context: context, world: bench.world), context)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// The hour of the fixed moment in whatever time zone the tests run in.
    private var hour: String {
        String(format: "%02d", Calendar.current.component(.hour, from: Date(timeIntervalSince1970: 1_797_768_612)))
    }

    @Test func everyDisplayIsFrozenFirstAndTheUserChoosesOnTheStage() async {
        let bench = Bench(), (model, context) = model(bench)
        model.shoot(.pick)
        await settle { model.recent.count == 1 }
        // The panel goes first, then every display stands still, then the result is announced.
        #expect(bench.order == ["dismiss", "stage", "flash"])
        #expect(bench.studio.targets.count == 2 && bench.studio.targets.contains(.display(1)) && bench.studio.targets.contains(.display(2)))
        #expect(bench.stages.count == 1 && bench.stages[0].frozen == [1, 2] && bench.stages[0].start == .pick && bench.stages[0].windows == [7] && !bench.stages[0].isQuick)
        #expect(model.recent.map(\.url.lastPathComponent) == ["Capture 2026-12-20 at \(hour).10.12.png"] && model.recent[0].preview != nil)
        // Saved is saved: the clipboard is left alone. Nothing lingers once it is done.
        #expect(bench.images.isEmpty && !model.isBusy && context.isClear && model.states.isEmpty)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    @Test func aDisplayCanBeTakenWholeByPointerOrByName() async {
        let bench = Bench(), (model, _) = model(bench)
        model.shoot(.screen)
        await settle { bench.stages.count == 1 && !model.isBusy }
        #expect(bench.stages[0].start == .display(2) && bench.stages[0].windows.isEmpty)
        model.shoot(.display(1))
        await settle { bench.stages.count == 2 && !model.isBusy }
        #expect(bench.stages[1].start == .display(1))
        // All displays at once: one file each, without a stage.
        model.shoot(.everything)
        await settle { model.recent.count == 4 }
        #expect(bench.stages.count == 2 && model.recent.count == 4)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    @Test func whatTheUserDecidesOnTheStageIsWhatHappens() async {
        let bench = Bench(), (model, _) = model(bench)
        bench.decision = { .copy($0) }
        model.shoot(.pick)
        await settle { !bench.images.isEmpty }
        #expect(bench.images.count == 1 && bench.images[0].starts(with: [0x89, 0x50, 0x4E, 0x47]) && model.recent.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: bench.folder.path), "copying leaves no file behind")

        bench.decision = { .pin($0) }
        model.shoot(.pick)
        await settle { model.pinned == 1 }
        #expect(bench.pinned.count == 1 && model.states.map(\.title) == ["1 pin"])
        model.unpinAll()

        // Backing out leaves nothing behind.
        bench.decision = { _ in nil }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: bench.folder.path).count) ?? 0
        model.shoot(.pick)
        await settle { bench.stages.count == 3 && !model.isBusy }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: bench.folder.path).count) ?? 0 == files && model.notice == nil)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    @Test func aRefusalOrMissingPermissionIsSaidPlainly() async {
        let bench = Bench(), (model, _) = model(bench)
        bench.studio.handsOver = false
        model.shoot(.pick)
        await settle { model.notice != nil }
        #expect(model.headline.title == "macOS did not hand over the picture." && model.headline.isAlert && bench.stages.isEmpty)

        let other = Bench(), (locked, _) = self.model(other)
        other.studio.allowed = false
        #expect(locked.headline.title == "Capture needs your say.")
        locked.shoot(.pick)
        #expect(other.studio.requests == 1 && other.order.isEmpty && locked.headline.title == "Capture needs Screen Recording.")
    }

    @Test func textInAFrameIsReadAndCopiedNotSaved() async {
        let bench = Bench(), (model, _) = model(bench)
        bench.decision = { .read($0) }
        model.shoot(.text)
        await settle { !bench.texts.isEmpty }
        #expect(bench.texts == ["First line\nSecond line"] && bench.stages[0].isQuick)
        await settle { model.notice != nil }
        #expect(model.headline == Headline(title: "2 lines copied.", detail: "First line"))
        #expect(model.recent.isEmpty && bench.images.isEmpty && !FileManager.default.fileExists(atPath: bench.folder.path))

        bench.lines = []
        model.shoot(.text)
        await settle { model.headline.isAlert }
        #expect(model.headline.title == "No text in that frame." && bench.texts.count == 1)
    }

    @Test func aTimedCaptureWaitsAndCanBeCalledOff() async {
        let bench = Bench(), (model, context) = model(bench)
        model.shoot(.screen, after: 5)
        #expect(bench.order == ["dismiss"] && bench.studio.targets.isEmpty && !context.isClear)
        model.stop()
        #expect(context.isClear)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.studio.targets.isEmpty)
    }

    @Test func capturesCanBeCopiedEditedPinnedAndThrownAway() async throws {
        let bench = Bench(), (model, context) = model(bench)
        model.shoot(.screen)
        await settle { model.recent.count == 1 }
        let item = try #require(model.recent.first)

        model.copy(item)
        #expect(bench.images.count == 1 && model.headline.title == "Copied.")
        // Editing a saved capture ends like the stage does: here, in another file.
        model.edit(item)
        await settle { model.recent.count == 2 }
        model.reveal(item)
        #expect(bench.edited == [item.url] && bench.revealed == [item.url])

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
        await settle { model.recent.count == 1 }
        #expect(!FileManager.default.fileExists(atPath: item.url.path) && model.pinned == 0)
        model.copy(item)
        #expect(model.headline.title == "That capture is gone.")
        model.togglePin(item)
        #expect(model.pinned == 0)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    @Test func everyKindOfCaptureHasKeysOfItsOwnThatStartItFromAnyApp() async {
        let bench = Bench(), (model, context) = model(bench)
        #expect(model.keys(for: .pick) == nil, "nothing is taken before the module starts")
        model.start()
        let book = context.host.shortcuts
        #expect(book.entries.map(\.id) == ["capture.pick", "capture.screen", "capture.text"])
        #expect(model.keys(for: .pick) == "⇧⌘A" && model.keys(for: .screen) == "⌃⇧⌘A" && model.keys(for: .text) == "⌥⇧⌘A" && model.keys(for: .everything) == nil)
        #expect(model.headline.detail == "⇧⌘A starts a capture from any app.")
        // The user's own keys show up where the default ones did.
        book.set(Shortcut.shiftCommand(1, "S", control: true), for: "capture.pick")
        #expect(model.keys(for: .pick) == "⌃⇧⌘S")
        // Switching the module off gives every shortcut back.
        context.revoke()
        #expect(book.entries.isEmpty)
    }

    @Test func thePaletteNamesEveryDisplayWhenThereIsMoreThanOne() async throws {
        let bench = Bench(), (model, _) = model(bench)
        #expect(model.commands(matching: "").map(\.id) == ["capture.pick", "capture.screen", "capture.screen.5", "capture.text", "capture.display.1", "capture.display.2", "capture.everything"])
        try #require(model.commands(matching: "").first { $0.title == "Capture Wide" }).run()
        await settle { bench.stages.count == 1 }
        #expect(bench.stages[0].start == .display(2))
        bench.displays = [DisplayChoice(id: 1, name: "Built-in")]
        #expect(model.commands(matching: "").map(\.id) == ["capture.pick", "capture.screen", "capture.screen.5", "capture.text"] && !model.isSearchable)
        model.attention(true)
        #expect(model.displays.count == 1)
        try? FileManager.default.removeItem(at: bench.folder)
    }
}

@MainActor
struct CanvasModelTests {
    private func canvas(_ width: Int = 800, _ height: Int = 600) throws -> CanvasModel {
        try #require(CanvasModel(shot: Shot(image: picture(width, height), scale: 2)))
    }

    private func draw(_ model: CanvasModel, _ tool: CanvasModel.Tool, from start: CGPoint, to end: CGPoint) {
        model.tool = tool
        model.press(at: start)
        model.drag(to: end)
        model.release()
    }

    @Test func everyToolLeavesItsOwnMarkInTheStyleInHand() throws {
        let model = try canvas()
        model.setInk(.red)
        model.setWidth(6)
        model.settleStyle()
        model.tool = .arrow
        model.press(at: CGPoint(x: 400, y: 300))
        model.drag(to: CGPoint(x: 523, y: 371))
        #expect(model.sheet.annotations.isEmpty, "nothing is kept before the pointer is let go")
        model.release()
        draw(model, .line, from: CGPoint(x: 420, y: 80), to: CGPoint(x: 700, y: 133))
        draw(model, .box, from: CGPoint(x: 230, y: 470), to: CGPoint(x: 130, y: 410))
        draw(model, .ellipse, from: CGPoint(x: 520, y: 430), to: CGPoint(x: 640, y: 520))
        draw(model, .hide, from: CGPoint(x: 40, y: 230), to: CGPoint(x: 160, y: 270))
        #expect(model.sheet.annotations.map(\.kind) == [
            .arrow(from: CGPoint(x: 400, y: 300), to: CGPoint(x: 523, y: 371)),
            .line(from: CGPoint(x: 420, y: 80), to: CGPoint(x: 700, y: 133)),
            .box(CGRect(x: 130, y: 410, width: 100, height: 60)),
            .ellipse(CGRect(x: 520, y: 430, width: 120, height: 90)),
            .redaction(CGRect(x: 40, y: 230, width: 120, height: 40)),
        ])
        #expect(model.sheet.annotations.allSatisfy { $0.style == Style(ink: .red, width: 6) })
        // What was drawn last is selected, so that it can be adjusted right away.
        #expect(model.selection?.kind == .redaction(CGRect(x: 40, y: 230, width: 120, height: 40)))

        // Steps count on by themselves; a slip of the hand draws nothing.
        model.tool = .step
        for x in [50.0, 110, 170] {
            model.press(at: CGPoint(x: x, y: 550))
            model.release()
        }
        #expect(model.sheet.annotations.suffix(3).map(\.kind) == [.step(at: CGPoint(x: 50, y: 550), number: 1), .step(at: CGPoint(x: 110, y: 550), number: 2),
                                                                  .step(at: CGPoint(x: 170, y: 550), number: 3)])
        draw(model, .arrow, from: CGPoint(x: 700, y: 500), to: CGPoint(x: 704, y: 503))
        #expect(model.sheet.annotations.count == 8, "\(model.sheet.annotations.map(\.kind))")
        // The picture shows it all, at the size of the capture where that is small enough.
        #expect(model.preview.width == 800 && model.rendered()?.width == 800)
    }

    @Test func whatIsThereCanBePickedMovedReshapedRestyledAndDeleted() throws {
        let model = try canvas()
        draw(model, .box, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 200))
        draw(model, .arrow, from: CGPoint(x: 500, y: 400), to: CGPoint(x: 600, y: 440))
        // Picking up the pointer keeps what was just drawn selected, to adjust it right away.
        model.tool = .select
        #expect(model.selection?.id == model.sheet.annotations.last?.id)

        // A click on the line of the frame picks it; a click inside it picks nothing.
        model.press(at: CGPoint(x: 200, y: 150))
        model.release()
        #expect(model.selection == nil)
        model.press(at: CGPoint(x: 200, y: 100))
        model.drag(to: CGPoint(x: 263, y: 137))
        model.release()
        #expect(model.selection?.kind == .box(CGRect(x: 163, y: 137, width: 200, height: 100)))

        // A corner reshapes it while the opposite one stays.
        model.press(at: CGPoint(x: 363, y: 237))
        model.drag(to: CGPoint(x: 433, y: 277))
        model.release()
        #expect(model.selection?.kind == .box(CGRect(x: 163, y: 137, width: 270, height: 140)))

        // The colour and the thickness in the toolbar go to what is selected.
        model.setInk(.green)
        model.setWidth(9)
        model.settleStyle()
        #expect(model.selection?.style == Style(ink: .green, width: 9))
        // Picking something else shows its style in the toolbar.
        model.press(at: CGPoint(x: 550, y: 420))
        model.release()
        #expect(model.style == Style() && model.selection?.kind == .arrow(from: CGPoint(x: 500, y: 400), to: CGPoint(x: 600, y: 440)))

        model.deleteSelected()
        #expect(model.sheet.annotations.count == 1 && model.selection == nil)
        // Each of these was one step: back through all of them, and forward again.
        for _ in 0..<5 { model.undo() }
        #expect(model.sheet.annotations.map(\.kind) == [.box(CGRect(x: 100, y: 100, width: 200, height: 100))] && model.sheet.canRedo)
        model.undo()
        #expect(model.sheet.annotations.isEmpty && !model.sheet.canUndo)
        for _ in 0..<7 { model.redo() }
        #expect(model.sheet.annotations.count == 1 && model.sheet.annotations[0].style.ink == .green && !model.sheet.canRedo)
    }

    @Test func whatIsMovedFallsIntoLineAndTheLinesShowWhileItDoes() throws {
        let model = try canvas()
        draw(model, .box, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 200))
        draw(model, .box, from: CGPoint(x: 400, y: 330), to: CGPoint(x: 500, y: 390))
        model.tool = .select
        model.press(at: CGPoint(x: 400, y: 360))
        // Moved to within a few points of the first one's left edge: it is pulled onto it.
        model.drag(to: CGPoint(x: 108, y: 360))
        #expect(model.selection?.frame(scale: 2).minX == 100 && model.guides.contains(Snap.Guide(isVertical: true, position: 100)))
        model.release()
        #expect(model.guides.isEmpty && model.selection?.kind == .box(CGRect(x: 100, y: 330, width: 100, height: 60)))

        // With ⇧ a line keeps to eighths of a turn and a frame stays square.
        model.tool = .line
        model.press(at: CGPoint(x: 600, y: 100))
        model.drag(to: CGPoint(x: 700, y: 109), isConstrained: true)
        model.release()
        if case .line(_, let end) = model.selection?.kind {
            #expect(abs(end.y - 100) < 0.001 && end.x > 700)
        } else {
            Issue.record("no line was drawn")
        }
        model.tool = .box
        model.press(at: CGPoint(x: 600, y: 300))
        model.drag(to: CGPoint(x: 680, y: 330), isConstrained: true)
        model.release()
        #expect(model.selection?.kind == .box(CGRect(x: 600, y: 300, width: 80, height: 80)))
    }

    @Test func textIsTypedInPlaceAndCanBeRewritten() throws {
        let model = try canvas()
        model.tool = .text
        model.setInk(.amber)
        model.press(at: CGPoint(x: 200, y: 300))
        #expect(model.typing == CanvasModel.Typing(origin: CGPoint(x: 200, y: 300), id: nil, text: ""))
        model.type("Start here")
        model.commitTyping()
        #expect(model.typing == nil && model.selection?.kind == .text(at: CGPoint(x: 200, y: 300), "Start here") && model.selection?.style.ink == .amber)
        // Nothing typed is nothing drawn, and Escape drops what was typed.
        model.press(at: CGPoint(x: 400, y: 100))
        model.commitTyping()
        model.press(at: CGPoint(x: 400, y: 100))
        model.type("never mind")
        model.cancelTyping()
        #expect(model.sheet.annotations.count == 1)

        // A double click opens it again; the picture leaves it out while the field stands in.
        model.tool = .select
        model.press(at: CGPoint(x: 210, y: 310), isDouble: true)
        #expect(model.typing?.text == "Start here" && model.typing?.id == model.sheet.annotations[0].id)
        model.type("Begin here")
        // Pressing somewhere else keeps what was typed.
        model.press(at: CGPoint(x: 700, y: 500))
        model.release()
        #expect(model.sheet.annotations.map(\.kind) == [.text(at: CGPoint(x: 200, y: 300), "Begin here")])
        // Rewritten to nothing, it is gone; one step back brings it home.
        model.press(at: CGPoint(x: 210, y: 310), isDouble: true)
        model.type("  ")
        model.commitTyping()
        #expect(model.sheet.annotations.isEmpty)
        model.undo()
        #expect(model.sheet.annotations.count == 1)
    }

    @Test func aLargeCaptureIsWorkedOnInASmallerCopyAndSavedAtFullSize() throws {
        let model = try canvas(5120, 2880)
        #expect(model.preview.width == 2400 && model.size == CGSize(width: 5120, height: 2880))
        draw(model, .box, from: CGPoint(x: 1000, y: 1000), to: CGPoint(x: 3000, y: 2000))
        #expect(model.sheet.annotations[0].kind == .box(CGRect(x: 1000, y: 1000, width: 2000, height: 1000)))
        #expect(try #require(model.rendered()).width == 5120)
        // Set on a background, the saved picture grows by the room around it.
        model.isDressed = true
        #expect(try #require(model.rendered()).width == 5120 + 224)
    }
}
