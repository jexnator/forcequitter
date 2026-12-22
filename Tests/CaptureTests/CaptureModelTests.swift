import AppKit
import CoreGraphics
import CoreText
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

/// A recorder that exists only here: it writes down what it was asked to record.
private final class Deck: Recording, @unchecked Sendable {
    private let lock = NSLock()
    private var started: [(take: Take, url: URL)] = []
    private var ends: [@Sendable () -> Void] = []
    private var stopped = 0
    /// Why it does not start, if it does not.
    var refusal: String?
    /// How long its recordings are; nil for one that got no picture.
    var seconds: TimeInterval? = 42

    var takes: [Take] { lock.withLock { started.map(\.take) } }
    var urls: [URL] { lock.withLock { started.map(\.url) } }
    var stops: Int { lock.withLock { stopped } }

    /// The display is unplugged, or the user ends the recording from the menu bar of macOS.
    func endByItself() { lock.withLock { ends }.forEach { $0() } }

    func start(_ take: Take, to url: URL, onEnd: @escaping @Sendable () -> Void) async throws -> any Tape {
        if let refusal { throw RecordingFailure(refusal) }
        lock.withLock {
            started.append((take, url))
            ends.append(onEnd)
        }
        return Reel(deck: self, url: url)
    }

    struct Reel: Tape {
        let deck: Deck
        let url: URL

        func stop() async -> TimeInterval? {
            deck.lock.withLock { deck.stopped += 1 }
            guard let seconds = deck.seconds else { return nil }
            try? Data("movie".utf8).write(to: url)
            return seconds
        }
    }
}

/// Everything else Capture would touch, written down instead of done.
@MainActor
private final class Bench {
    let studio = Studio()
    let deck = Deck()
    let pulse = Pulse()
    var clock = Date(timeIntervalSince1970: 1_797_768_612)
    var played: [URL] = []
    var uses: [Stage.Use] = []
    let folder = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    var displays = [DisplayChoice(id: 1, name: "Built-in"), DisplayChoice(id: 2, name: "Wide")]
    /// What the user does on the stage, given what they captured.
    var decision: (Shot) -> Stage.Outcome? = { .save($0) }
    var stages: [(frozen: [CGDirectDisplayID], start: Stage.Start, windows: [CGWindowID], isQuick: Bool)] = []
    /// The frame the user draws for a recording; nil if they back out.
    var frame: CGRect? = CGRect(x: 100, y: 200, width: 640, height: 360)
    var lines = ["First line", "Second line"]
    var images: [Data] = []
    var texts: [String] = []
    var files: [URL] = []
    var revealed: [URL] = []
    /// What was said below the status item, and how often the way into System Settings was taken.
    var said: [Headline] = []
    var settingsOpened = 0
    /// How often a recording was opened to look at it.
    var reels = 0
    var edited: [URL] = []
    var pinned: [URL] = []
    var taken = 0
    var closers: [URL: @MainActor () -> Void] = [:]
    var order: [String] = []
    /// What the dialog for name and place was shown with, and what the user answers it: by
    /// default the name and the folder that are offered.
    var asked: [(name: String, folder: URL)] = []
    var answer: (String, URL) -> URL? = { name, folder in folder.appending(path: name + ".png") }
    /// The slips shown in the corner, how many of them were taken away, and what the last one offers.
    var slips: [String] = []
    var slipsGone = 0
    var offer: (title: String, run: @MainActor () -> Void)?

    var world: CaptureModel.World {
        var world = CaptureModel.World(shooter: studio)
        world.folder = folder
        world.now = { self.clock }
        world.recorder = deck
        world.play = { self.played.append($0) }
        world.displays = { self.displays }
        world.displayUnderPointer = { 2 }
        world.stage = { frozen, start, windows, use in
            self.order.append("stage")
            self.stages.append((frozen.map(\.display).sorted(), start, windows.map(\.id), use == .read))
            self.uses.append(use)
            if use == .frame { return self.frame.map { .area($0, on: 2) } }
            return frozen.first.flatMap { self.decision($0.shot) }
        }
        world.edit = { url in
            self.edited.append(url)
            return self.decision(Shot(image: picture(), scale: 2))
        }
        world.slipSeconds = 0.2
        world.slip = { slip in
            self.slips.append(slip.title)
            self.offer = slip.offer
            return { self.slipsGone += 1 }
        }
        world.ask = { name, folder in
            self.asked.append((name, folder))
            return self.answer(name, folder)
        }
        world.read = { _ in await MainActor.run { self.lines } }
        world.copyImage = { self.images.append($0) }
        world.copyText = { self.texts.append($0) }
        world.reveal = { self.revealed.append($0) }
        world.copyFile = { self.files.append($0) }
        world.openSettings = { self.settingsOpened += 1 }
        world.reel = { _ in
            await MainActor.run { self.reels += 1 }
            return (42, picture(264, 165))
        }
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
        host.onAnnounce = { bench.said.append($0) }
        let context = ModuleContext(host: host, directory: bench.folder, pulse: bench.pulse)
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
        await settle { model.recent.first?.preview != nil }
        // The panel goes first, then every display stands still, then the result is announced.
        #expect(bench.order == ["dismiss", "stage", "flash"])
        #expect(bench.studio.targets.count == 2 && bench.studio.targets.contains(.display(1)) && bench.studio.targets.contains(.display(2)))
        #expect(bench.stages.count == 1 && bench.stages[0].frozen == [1, 2] && bench.stages[0].start == .pick && bench.stages[0].windows == [7] && !bench.stages[0].isQuick)
        #expect(model.recent.map(\.url.lastPathComponent) == ["Capture 2026-12-20 at \(hour).10.12.png"] && model.recent[0].preview != nil)
        // Saved is saved: the clipboard is left alone. Nothing lingers once the slip that says so is gone.
        await settle { bench.slipsGone == 1 }
        #expect(bench.images.isEmpty && !model.isBusy && context.isClear && model.states.isEmpty)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    @Test func savingAsksForNameAndPlaceAndRemembersTheFolder() async throws {
        let bench = Bench(), (model, _) = model(bench)
        let elsewhere = bench.folder.appending(path: "Report", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        // The first time the usual folder and a name by the clock are offered.
        bench.answer = { _, _ in elsewhere.appending(path: "Step one.png") }
        model.shoot(.pick)
        await settle { bench.asked.count == 1 && !model.isBusy }
        #expect(bench.asked[0].folder == bench.folder && bench.asked[0].name.hasPrefix("Capture ") && !bench.asked[0].name.hasSuffix(".png"))
        #expect(FileManager.default.fileExists(atPath: elsewhere.appending(path: "Step one.png").path))
        // Wherever it went and whatever it is called, it is among the latest, with what it is.
        await settle { model.recent.contains { $0.url.lastPathComponent == "Step one.png" } }
        let saved = try #require(model.recent.first { $0.url.lastPathComponent == "Step one.png" })
        #expect(saved.facts?.pixels == CGSize(width: 320, height: 200) && (saved.facts?.bytes ?? 0) > 0)
        // From then on the folder that was chosen is the one offered, also after the app starts again.
        bench.answer = { name, folder in folder.appending(path: name + ".png") }
        model.shoot(.pick)
        await settle { bench.asked.count == 2 && !model.isBusy }
        #expect(bench.asked[1].folder.path == elsewhere.path)
        let (later, _) = self.model(bench)
        #expect(later.settings.lastFolder == elsewhere.path)
        // A second capture in the same second is offered a name that is still free.
        later.shoot(.pick)
        await settle { bench.asked.count == 3 && !later.isBusy }
        #expect(bench.asked[2].name == bench.asked[1].name + " 2")
        // Backing out of the dialog saves nothing, and what was drawn is on the clipboard instead.
        bench.answer = { _, _ in nil }
        later.shoot(.pick)
        await settle { bench.asked.count == 4 && !later.isBusy }
        let kept = try FileManager.default.contentsOfDirectory(atPath: elsewhere.path)
        #expect(bench.images.count == 1 && kept.count == 3)
        // A remembered folder that is gone falls back to the usual one.
        try FileManager.default.removeItem(at: elsewhere)
        later.shoot(.pick)
        await settle { bench.asked.count == 5 && !later.isBusy }
        #expect(bench.asked[4].folder == bench.folder)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    @Test func aSlipInTheCornerSaysWhatBecameOfTheCaptureAndKeepsAWayOpen() async throws {
        let bench = Bench(), (model, context) = model(bench)
        // Copied: the slip says so, and offers to save it after all.
        bench.decision = { .copy($0) }
        model.shoot(.pick)
        await settle { bench.slips.count == 1 && !model.isBusy }
        #expect(bench.slips == ["Copied"] && bench.offer?.title == "Save…" && bench.asked.isEmpty && context.notes.contains("Shows what became of the capture"))
        // Taking the offer asks for name and place, and the slip of the copy makes room for the one that says it is saved.
        bench.offer?.run()
        #expect(bench.asked.count == 1 && bench.slips == ["Copied", "Saved"] && bench.slipsGone == 1 && bench.offer?.title == "Show")
        bench.offer?.run()
        #expect(bench.revealed.count == 1 && bench.revealed[0].pathExtension == "png")
        // After a few seconds it goes by itself, and nothing of it is left.
        await settle { bench.slipsGone == 2 }
        #expect(bench.slipsGone == 2 && !context.notes.contains("Shows what became of the capture"))
        // Backing out of the dialog shows no slip: nothing was saved.
        bench.decision = { .save($0) }
        bench.answer = { _, _ in nil }
        model.shoot(.pick)
        await settle { bench.asked.count == 2 && !model.isBusy }
        #expect(bench.slips.count == 2)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    @Test func theLatestSayWhenTheyWereMadeTheWayOneSaysIt() throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12)))
        func ago(days: Int, hours: Int = 0) throws -> Date {
            try #require(calendar.date(byAdding: DateComponents(day: -days, hour: -hours), to: now))
        }
        func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
        let today = try ago(days: 0, hours: 2), yesterday = try ago(days: 1), sunday = try ago(days: 3), autumn = try ago(days: 40), last = try ago(days: 400)
        #expect(Gallery.when(today, now: now) == "Today, \(time(today))")
        #expect(Gallery.when(yesterday, now: now) == "Yesterday, \(time(yesterday))")
        #expect(Gallery.when(sunday, now: now) == "\(sunday.formatted(.dateTime.weekday(.wide))), \(time(sunday))")
        #expect(Gallery.when(autumn, now: now) == "\(autumn.formatted(.dateTime.day().month(.abbreviated))), \(time(autumn))")
        #expect(Gallery.when(last, now: now) == last.formatted(.dateTime.day().month(.abbreviated).year()))
        #expect(Gallery.when(nil, now: now) == "Some time ago")
        // What it is called and how large it is; a recording says how long it is.
        let still = CaptureItem(url: URL(filePath: "/tmp/Step one.png"), facts: Export.Facts(date: nil, bytes: 23_000, pixels: CGSize(width: 1280, height: 800)))
        #expect(Gallery.detail(still) == "Step one · 1280 × 800 · 23 KB" && !still.isMovie)
        let movie = CaptureItem(url: URL(filePath: "/tmp/Recording.mp4"), facts: Export.Facts(date: nil, bytes: 24_300_000, pixels: nil, seconds: 725))
        #expect(Gallery.detail(movie) == "Recording · 12:05 · 24.3 MB" && movie.isMovie)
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
        await settle { model.recent.count == 4 && !bench.said.isEmpty }
        #expect(bench.stages.count == 2 && model.recent.count == 4)
        // Nothing was seen of it on the way, so it is said, with a way to the files.
        #expect(bench.said.last?.title == "2 captures saved." && bench.said.last?.detail == "One per display, in \(bench.folder.lastPathComponent).")
        bench.said.last?.offer?.run()
        #expect(bench.revealed.count == 1)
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
        #expect(bench.pinned.count == 1 && model.states.map(\.title) == ["1 capture pinned"])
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
        #expect(locked.headline == Headline(title: "Capture needs your yes.", detail: "Screen Recording is off for Forcequitter.", offer: .init("Open settings") {}))
        // The way there leads through macOS, which lists only an app that has asked.
        locked.headline.offer?.run()
        #expect(other.studio.requests == 1 && other.settingsOpened == 1)
        // Pressed in another app: said below the status item, with the same way there.
        locked.shoot(.pick)
        #expect(other.studio.requests == 2 && other.order == ["flash"] && other.said.map(\.title) == ["Capture needs Screen Recording."])
        other.said.last?.offer?.run()
        #expect(other.settingsOpened == 2)
    }

    @Test func textInAFrameIsReadAndCopiedNotSaved() async {
        let bench = Bench(), (model, _) = model(bench)
        bench.decision = { .read($0) }
        model.shoot(.text)
        await settle { !bench.texts.isEmpty }
        #expect(bench.texts == ["First line\nSecond line"] && bench.stages[0].isQuick)
        await settle { model.notice != nil }
        // Nobody is looking at the panel: it is said outside, and still in the header soon after.
        let copied = Headline(title: "2 lines copied.", detail: "First line")
        #expect(bench.said == [copied] && model.headline == copied)
        #expect(model.recent.isEmpty && bench.images.isEmpty && !FileManager.default.fileExists(atPath: bench.folder.path))

        bench.lines = []
        model.shoot(.text)
        await settle { model.headline.isAlert }
        #expect(model.headline.title == "No text in that frame." && bench.texts.count == 1 && bench.said.count == 2)
        // With the panel open the header says it, and nothing comes up beside it.
        model.attention(true)
        bench.lines = ["Only line"]
        model.shoot(.text)
        await settle { model.headline.title == "1 line copied." }
        #expect(model.headline.title == "1 line copied." && bench.said.count == 2)
    }

    @Test func aTimedCaptureWaitsAndCanBeCalledOff() async {
        let bench = Bench(), (model, context) = model(bench)
        model.shoot(.screen, after: 5)
        #expect(bench.order == ["dismiss"] && bench.studio.targets.isEmpty && !context.isClear)
        // The seconds are counted where they can be seen, with a way to call it off.
        #expect(bench.said.map(\.title) == ["Capture in 5 s."] && bench.said[0].offer?.title == "Cancel")
        bench.said[0].offer?.run()
        #expect(context.isClear)
        model.shoot(.screen, after: 5)
        model.stop()
        #expect(context.isClear)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(bench.studio.targets.isEmpty)
        // At the end of the seconds it is taken like any other.
        model.shoot(.screen, after: 1)
        await settle { bench.stages.count == 1 }
        #expect(bench.said.last?.title == "Capture in 1 s." && bench.stages.count == 1)
        await settle { !model.isBusy }
        // One taken by hand in the meantime takes the place of the one that is waited for.
        model.shoot(.screen, after: 1)
        model.shoot(.pick)
        await settle { bench.stages.count == 2 && !model.isBusy }
        try? await Task.sleep(for: .milliseconds(1_100))
        #expect(bench.stages.count == 2 && bench.stages[1].start == .pick)
        try? FileManager.default.removeItem(at: bench.folder)
    }

    @Test func thePlanOfTheDisplaysKeepsTheirPlacesAndProportions() {
        let room = CGSize(width: 100, height: 40)
        // A laptop on the left of a wide display, their lower edges level.
        let plan = DisplayMap.plan(of: [CGRect(x: -1500, y: 500, width: 1500, height: 1000), CGRect(x: 0, y: 0, width: 3500, height: 1500)], in: room)
        #expect(plan.size == CGSize(width: 100, height: 30) && plan.spots == [CGRect(x: 0, y: 10, width: 30, height: 20), CGRect(x: 30, y: 0, width: 70, height: 30)])
        // One above the other: the height is what limits them.
        let stack = DisplayMap.plan(of: [CGRect(x: 0, y: 0, width: 2000, height: 1000), CGRect(x: 0, y: 1000, width: 1000, height: 1000)], in: room)
        #expect(stack.size == CGSize(width: 40, height: 40) && stack.spots[1] == CGRect(x: 0, y: 20, width: 20, height: 20))
        // Displays that do not say where they are stand side by side, and none is no reason to divide by nothing.
        #expect(DisplayMap.plan(of: [.zero, .zero], in: room).spots.map(\.minX) == [0, 50])
        #expect(DisplayMap.plan(of: [], in: room).spots.isEmpty)
    }

    @Test func capturesCanBeCopiedEditedPinnedAndThrownAway() async throws {
        let bench = Bench(), (model, context) = model(bench)
        model.shoot(.screen)
        await settle { model.recent.count == 1 }
        let item = try #require(model.recent.first)

        model.copy(item)
        #expect(bench.images.count == 1 && model.headline.title == "Copied.")
        // The words in it are still to be had long after it was taken.
        model.copyText(of: item)
        await settle { bench.texts.count == 1 }
        #expect(bench.texts == ["First line\nSecond line"])
        // Editing a saved capture ends like the stage does: here, in another file.
        model.edit(item)
        await settle { model.recent.count == 2 }
        model.reveal(item)
        #expect(bench.edited == [item.url] && bench.revealed == [item.url])

        // A pin is a window that stays, so it shows up in what the module holds.
        await settle { bench.slipsGone == bench.slips.count }
        model.togglePin(item)
        #expect(model.isPinned(item) && model.states.map(\.title) == ["1 capture pinned"] && context.notes == ["Keeps a capture pinned on screen"])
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
        #expect(book.entries.map(\.id) == ["capture.pick", "capture.screen", "capture.text", "capture.record"])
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
        #expect(model.commands(matching: "").map(\.id) == ["capture.pick", "capture.screen", "capture.screen.5", "capture.text", "capture.display.1", "capture.display.2", "capture.everything",
                                                           "capture.record", "capture.record.area", "capture.record.1", "capture.record.2", "capture.record.everything"])
        try #require(model.commands(matching: "").first { $0.title == "Capture Wide" }).run()
        await settle { bench.stages.count == 1 }
        #expect(bench.stages[0].start == .display(2))
        bench.displays = [DisplayChoice(id: 1, name: "Built-in")]
        #expect(model.commands(matching: "").map(\.id) == ["capture.pick", "capture.screen", "capture.screen.5", "capture.text", "capture.record", "capture.record.area"] && !model.isSearchable)
        model.attention(true)
        #expect(model.displays.count == 1)
        try? FileManager.default.removeItem(at: bench.folder)
    }
}

@MainActor
struct CanvasModelTests {
    private func canvas(_ width: Int = 800, _ height: Int = 600) throws -> CanvasModel {
        let model = try #require(CanvasModel(shot: Shot(image: picture(width, height), scale: 2)))
        // The same colour to begin with in every test, whichever shows best on the picture.
        model.setInk(.violet)
        return model
    }

    @Test func noToolIsInHandWhileTheCaptureIsStillBeingFramed() throws {
        // Made for the stage, a canvas starts loose: the frame around it can still be put right.
        func loose() throws -> CanvasModel { try #require(CanvasModel(shot: Shot(image: picture(800, 600), scale: 2), isLoose: true)) }
        let model = try loose()
        #expect(model.isLoose && model.tool == .arrow && model.sheet.annotations.isEmpty)
        // Whatever is done with the tools first ends that: taking one up, even the one that would be in hand,
        model.tool = .arrow
        #expect(!model.isLoose)
        // a colour, a thickness, a colour of one's own, a typeface.
        let changes: [(CanvasModel) -> Void] = [{ $0.setInk(.red) }, { $0.setWidth(5) }, { $0.mix(hue: 0.5) }, { $0.toggleMixer() }, { $0.letter { $0.isItalic = true } }, { $0.tool = .text }]
        for change in changes {
            let fresh = try loose()
            change(fresh)
            #expect(!fresh.isLoose)
        }
        // What is in the frame can be handed over as it is before anything was touched.
        let untouched = try loose()
        #expect(untouched.rendered()?.width == 800 && untouched.isLoose)
        // A canvas for a picture that already exists has its tool in hand from the start.
        #expect(try !canvas().isLoose && !(try #require(CanvasModel(shot: Shot(image: picture(800, 600), scale: 2)))).isLoose)
    }

    @Test func drawingBeginsWithAColourThatShowsOnTheCapture() throws {
        // The picture of these tests is of a middle tone, on which the app's violet would be lost.
        let dull = try #require(CanvasModel(shot: Shot(image: picture(800, 600), scale: 2)))
        #expect(dull.style == Style(ink: .black) && !dull.sheet.canUndo)
        // On a white page it is the app's own.
        let context = try #require(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let white = try #require(context.makeImage()), page = try #require(CanvasModel(shot: Shot(image: white, scale: 2)))
        #expect(page.style == Style())
        // What is drawn first has that colour, and the colour that is chosen then is the one to go on with.
        dull.tool = .line
        dull.press(at: CGPoint(x: 100, y: 100))
        dull.drag(to: CGPoint(x: 300, y: 200))
        dull.release()
        #expect(dull.sheet.annotations.first?.style.ink == .black)
        dull.tool = .arrow
        dull.setInk(.red)
        #expect(dull.sheet.annotations.first?.style.ink == .black && dull.style.ink == .red)
    }

    private func draw(_ model: CanvasModel, _ tool: CanvasModel.Tool, from start: CGPoint, to end: CGPoint) {
        model.tool = tool
        model.press(at: start)
        model.drag(to: end)
        model.release()
    }

    @Test func theMarkerIsPickedByItsKeyAndLaysAHighlight() throws {
        let model = try canvas()
        #expect(CanvasModel.Tool.allCases.map(\.key) == ["v", "a", "l", "r", "o", "n", "t", "m", "h"] && Set(CanvasModel.Tool.allCases.map(\.key)).count == 9)
        #expect(CanvasModel.Tool.mark.title == "Highlight")
        draw(model, .mark, from: CGPoint(x: 100, y: 200), to: CGPoint(x: 500, y: 240))
        #expect(model.sheet.annotations.map(\.kind) == [.highlight(CGRect(x: 100, y: 200, width: 400, height: 40))])
        // The tools fit the row that holds them.
        #expect(Toolbar.bar.width >= 882)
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

    @Test func aColourOfOnesOwnIsMixedOrTakenOutOfThePicture() throws {
        let model = try canvas()
        draw(model, .box, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 200))
        #expect(model.custom == nil && !model.hasDrawer)
        // The well opens the sliders. Nothing changes colour before one of them is moved.
        model.toggleMixer()
        #expect(model.isMixing && model.hasDrawer && model.selection?.style.ink == .violet)
        // A slider that is dragged is one step back, however many values it passes.
        for hue in [0.1, 0.3, 0.5] { model.mix(hue: hue) }
        model.mix(saturation: 0.5)
        model.settleStyle()
        let mixed = Ink(hue: 0.5, saturation: 0.5, brightness: Ink.violet.mix.brightness)
        #expect(model.custom == mixed && model.style.ink == mixed && model.selection?.style.ink == mixed)
        model.undo()
        #expect(model.sheet.annotations[0].style.ink == .violet && model.sheet.canUndo, "the frame itself is still one step back")
        model.redo()
        // A fixed colour in between; the own one keeps its place and comes back with a click on its well.
        model.setInk(.red)
        model.toggleMixer()
        #expect(!model.isMixing && model.custom == mixed && model.style.ink == .red)
        model.toggleMixer()
        #expect(model.isMixing && model.style.ink == mixed)

        // Out of the picture: the colour under the pointer shows while it moves, and a click takes it.
        let ground = Ink(red: 0.4, green: 0.5, blue: 0.6)
        func isGround(_ ink: Ink?) -> Bool { ink.map { abs($0.red - 0.4) < 0.01 && abs($0.green - 0.5) < 0.01 && abs($0.blue - 0.6) < 0.01 } ?? false }
        model.hover(at: CGPoint(x: 400, y: 300))
        #expect(model.hovered == nil, "only while a colour is being taken")
        model.isPicking = true
        model.hover(at: CGPoint(x: 400, y: 300))
        #expect(isGround(model.hovered))
        model.hover(at: nil)
        #expect(model.hovered == nil)
        let count = model.sheet.annotations.count
        model.press(at: CGPoint(x: 400, y: 300))
        model.release()
        #expect(!model.isPicking && isGround(model.custom) && isGround(model.style.ink) && model.sheet.annotations.count == count, "the click draws nothing")
        // The sliders stand where that colour is mixed.
        #expect(abs(model.mixer.hue - ground.mix.hue) < 0.01 && abs(model.mixer.saturation - ground.mix.saturation) < 0.02)
        // Putting the sliders away also ends the taking of a colour.
        model.isPicking = true
        model.isMixing = false
        #expect(!model.isPicking && model.hovered == nil)
    }

    @Test func textHasATypefaceAWeightAndStylesOfItsOwn() throws {
        let model = try canvas()
        #expect(!model.showsLettering && !model.hasDrawer)
        model.tool = .text
        #expect(model.showsLettering && model.hasDrawer)
        // What is chosen before typing is how the text is set.
        model.letter { $0.face = .serif }
        model.letter { $0.isItalic = true }
        model.setWidth(5)
        model.settleStyle()
        model.press(at: CGPoint(x: 200, y: 300))
        model.type("Look here")
        model.commitTyping()
        let look = Style(width: 5, face: .serif, isItalic: true)
        #expect(model.selection?.style == look, "the width leaves the typeface alone")
        // Changed while the text is selected, it is the text that changes, in one step back each.
        model.letter { $0.heft = .light }
        model.letter { $0.isUnderlined.toggle() }
        #expect(model.selection?.style == Style(width: 5, face: .serif, heft: .light, isItalic: true, isUnderlined: true))
        model.undo()
        model.undo()
        #expect(model.sheet.annotations[0].style == look)

        // With something else selected the typeface is of no interest, and choosing one leaves it as it is.
        draw(model, .box, from: CGPoint(x: 500, y: 100), to: CGPoint(x: 700, y: 200))
        #expect(!model.showsLettering)
        let box = try #require(model.selection)
        model.letter { $0.face = .marker }
        #expect(model.selection == box && model.style.face == .marker)
        // Selecting the text again brings its own look back into the hand.
        model.tool = .select
        model.press(at: CGPoint(x: 220, y: 320))
        model.release()
        #expect(model.showsLettering && model.style == look)
    }

    @Test func theAppWritesWithTheSystemsOwnTypefaces() throws {
        // The core alone knows families by name. A canvas brings the search for the system's designs with it.
        _ = try canvas()
        #expect(Lettering.typefaces is SystemTypefaces)
        func name(_ style: Style) -> String { CTFontCopyPostScriptName(Lettering.font(style, size: 24)) as String }
        // The round typeface has every weight, which no family found by name has.
        #expect(Set(Heft.allCases.map { name(Style(face: .round, heft: $0)) }).count == 3 && Lettering.offers(.light, in: .round))
        // Four designs, four different fonts, and none of them a family found by name.
        let designs = [Face.sans, .serif, .mono, .round].map { name(Style(face: $0, heft: .regular)) }
        #expect(Set(designs).count == 4 && designs.allSatisfy { !$0.hasPrefix("Helvetica") && !$0.hasPrefix("Georgia") && !$0.hasPrefix("Menlo") && !$0.hasPrefix("Arial") })
        // Bold stays bold when it is slanted.
        let slanted = Lettering.cut(Style(face: .sans, heft: .bold, isItalic: true), size: 24)
        #expect(!slanted.isLeaned && CTFontGetSymbolicTraits(slanted.font).isSuperset(of: [.traitItalic, .traitBold]))
        // The two written by hand are the families the core finds by name.
        #expect(name(Style(face: .hand, heft: .bold)) == CTFontCopyPostScriptName(NamedTypefaces().cut(Style(face: .hand, heft: .bold), size: 24).font) as String)
        // Every look is a font at the size asked for, leaned over only where there is no slanted cut.
        for face in Face.allCases {
            let cut = Lettering.cut(Style(face: face, isItalic: true), size: 18)
            #expect(CTFontGetSize(cut.font) == 18 && cut.isLeaned != CTFontGetSymbolicTraits(cut.font).contains(.traitItalic), "\(face)")
        }
    }

    @Test func theKeysOfTheCanvasAlsoSetTextAndTakeAColour() throws {
        let model = try canvas(), view = CanvasView(model: model)
        func press(_ key: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                               characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { return false }
            return view.handle(event)
        }
        // Without text in hand, ⌘B and its kin are not the canvas's keys.
        model.tool = .arrow
        #expect(!press("b", 11, .command) && model.style.heft == .bold)
        model.tool = .text
        #expect(press("b", 11, .command) && model.style.heft == .regular && press("b", 11, .command) && model.style.heft == .bold)
        #expect(press("i", 34, .command) && press("u", 32, .command) && press("x", 7, [.command, .shift]))
        #expect(model.style.isItalic && model.style.isUnderlined && model.style.isStruck)
        // While text is typed the styles still answer; every other key is the text's.
        model.press(at: CGPoint(x: 200, y: 300))
        #expect(press("u", 32, .command) && !model.style.isUnderlined && !press("a", 0) && !press("z", 6, .command) && model.tool == .text)
        model.cancelTyping()
        // I takes a colour out of the picture, and brings the sliders out to show it.
        #expect(press("i", 34) && model.isPicking && model.isMixing && press("i", 34) && !model.isPicking)
        #expect(press("a", 0) && model.tool == .arrow)
        view.close()
    }

    @Test func theToolsStandNextToTheCaptureAndTheirSecondRowOpensAwayFromIt() {
        let display = CGRect(x: 0, y: 0, width: 1512, height: 982), both = Toolbar.size(hasDrawer: true).height
        // In the middle of the display: right under the capture, centred on it, opening downward.
        let middle = Stage.place(under: CGRect(x: 300, y: 200, width: 900, height: 400), in: display)
        #expect(middle.origin == CGPoint(x: 750 - Toolbar.bar.width / 2, y: 982 - 600 - 10 - Toolbar.bar.height) && !middle.opensUpward)
        // Too little room below for both rows: above the capture, opening upward.
        let low = Stage.place(under: CGRect(x: 300, y: 500, width: 900, height: 982 - 500 - 60), in: display)
        #expect(low.origin.y == 982 - 500 + 10 && low.opensUpward)
        // The whole display: inside its lower edge, opening upward into the capture.
        let whole = Stage.place(under: CGRect(x: 0, y: 0, width: 1512, height: 982), in: display)
        #expect(whole.origin == CGPoint(x: 756 - Toolbar.bar.width / 2, y: 14) && whole.opensUpward)
        // At the edge of the display the tools stay on it, also on a display to the left of the main one.
        let left = CGRect(x: -3440, y: 300, width: 3440, height: 1440)
        let edge = Stage.place(under: CGRect(x: 0, y: 100, width: 200, height: 200), in: left)
        #expect(edge.origin == CGPoint(x: -3440 + 8, y: 300 + 1440 - 300 - 10 - Toolbar.bar.height) && !edge.opensUpward)

        // The window is the tools and the room for their shadow. The first row never moves.
        let closed = Stage.frame(of: middle, hasDrawer: false), open = Stage.frame(of: middle, hasDrawer: true)
        #expect(closed == CGRect(origin: middle.origin, size: Toolbar.bar).insetBy(dx: -Toolbar.margin, dy: -Toolbar.margin))
        #expect(open.maxY == closed.maxY && open.height == both + Toolbar.margin * 2 && open.minX == closed.minX)
        let up = Stage.frame(of: whole, hasDrawer: true)
        #expect(up.minY == 14 - Toolbar.margin && up.height == both + Toolbar.margin * 2)
        #expect(open.minY >= display.minY - Toolbar.margin && Stage.frame(of: low, hasDrawer: true).maxY <= display.maxY + Toolbar.margin)
    }

    @Test func aFrameStaysOpenToBePutRightUntilItIsAccepted() {
        // A display of 800 by 500 points with one window on it.
        var answers: [CGRect?] = []
        let window = WindowInfo(id: 7, frame: CGRect(x: 500, y: 300, width: 200, height: 150), title: "Notes", app: "Editor")
        let view = StageView(shot: Shot(image: picture(1600, 1000), scale: 2), display: CGMainDisplayID(), windows: [window]) { _, hole in answers.append(hole) }
        view.frame = CGRect(x: 0, y: 0, width: 800, height: 500)
        // Where the frame is said to be while it is put right, for the tools that stand under it.
        var said: [(hole: CGRect?, isSettled: Bool)] = []
        view.onFrame = { said.append(($0, $1)) }
        // The view counts from its top left; an event from the bottom left of what it lies in.
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 500 - y), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                               eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func drag(from start: CGPoint, to end: CGPoint) {
            view.mouseDown(with: event(.leftMouseDown, start.x, start.y))
            view.mouseDragged(with: event(.leftMouseDragged, end.x, end.y))
            view.mouseUp(with: event(.leftMouseUp, end.x, end.y))
        }

        // A hand that only trembled drew nothing.
        drag(from: CGPoint(x: 50, y: 50), to: CGPoint(x: 52, y: 51))
        #expect(view.hole == nil && !view.isAdjusting)
        #expect(said.isEmpty)
        // A frame that is drawn is not taken yet: it stays open, and it is said where it stands.
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 220))
        #expect(view.hole == CGRect(x: 100, y: 100, width: 200, height: 120) && view.isAdjusting && answers.isEmpty)
        #expect(said.count == 1 && said[0].hole == view.hole && said[0].isSettled)
        // No OK button stands under it unless one was asked for: the tools take its place.
        #expect(view.subviews.isEmpty)
        // A corner pulls two sides, an edge one. On the way it is said where the frame is, and at the end where it rests.
        drag(from: CGPoint(x: 300, y: 220), to: CGPoint(x: 340, y: 260))
        #expect(view.hole == CGRect(x: 100, y: 100, width: 240, height: 160))
        #expect(said.count == 3 && said[1].hole == view.hole && !said[1].isSettled && said[2].hole == view.hole && said[2].isSettled)
        drag(from: CGPoint(x: 100, y: 180), to: CGPoint(x: 60, y: 400))
        #expect(view.hole == CGRect(x: 60, y: 100, width: 280, height: 160))
        // A side pulled past the one across from it stops short of it, and comes back.
        drag(from: CGPoint(x: 200, y: 100), to: CGPoint(x: 200, y: 480))
        #expect(view.hole == CGRect(x: 60, y: 248, width: 280, height: 12))
        drag(from: CGPoint(x: 200, y: 248), to: CGPoint(x: 200, y: 100))
        #expect(view.hole == CGRect(x: 60, y: 100, width: 280, height: 160))
        // Held inside, the whole frame moves, and stays on the display.
        drag(from: CGPoint(x: 200, y: 180), to: CGPoint(x: 230, y: 200))
        #expect(view.hole == CGRect(x: 90, y: 120, width: 280, height: 160))
        drag(from: CGPoint(x: 200, y: 180), to: CGPoint(x: 900, y: 900))
        #expect(view.hole == CGRect(x: 520, y: 340, width: 280, height: 160) && view.isAdjusting && answers.isEmpty)
        // Starting outside it draws a new one, and the old one is said to be gone first; a click on a window takes the window.
        said = []
        drag(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 120, y: 90))
        #expect(view.hole == CGRect(x: 20, y: 20, width: 100, height: 70))
        #expect(said.count == 2 && said[0].hole == nil && said[1].hole == view.hole && said[1].isSettled)
        drag(from: CGPoint(x: 600, y: 400), to: CGPoint(x: 600, y: 400))
        #expect(view.hole == CGRect(x: 500, y: 300, width: 200, height: 150) && view.isAdjusting)

        // The pointer says what a press would do: pull at a side, move the frame, or draw a new one.
        #expect(view.cursor(at: CGPoint(x: 500, y: 375)) == .resizeLeftRight && view.cursor(at: CGPoint(x: 600, y: 450)) == .resizeUpDown)
        #expect(view.cursor(at: CGPoint(x: 600, y: 380)) == .openHand && view.cursor(at: CGPoint(x: 100, y: 100)) == .crosshair)

        // Return, OK or a double click inside says: this is the one.
        view.accept()
        #expect(answers == [CGRect(x: 500, y: 300, width: 200, height: 150)])
        view.mouseDown(with: event(.leftMouseDown, 600, 400, clicks: 2))
        #expect(answers.count == 2)
        // A right click is the way out. Once a part is taken, the display takes nothing more.
        view.rightMouseDown(with: event(.rightMouseDown, 10, 10))
        #expect(answers.count == 3 && answers[2] == nil)
        view.isLocked = true
        drag(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 120, y: 90))
        view.accept()
        view.rightMouseDown(with: event(.rightMouseDown, 10, 10))
        #expect(answers.count == 3 && view.hole == CGRect(x: 500, y: 300, width: 200, height: 150))
        #expect(view.cursor(at: CGPoint(x: 600, y: 380)) == .arrow)
        // A frame can be set as if it had been drawn, and taken away again. For a recording an OK button stands under it.
        var places: [CGRect?] = []
        let asking = StageView(shot: Shot(image: picture(1600, 1000), scale: 2), display: CGMainDisplayID(), windows: [], asksForOK: true) { _, _ in }
        asking.frame = view.frame
        asking.onFrame = { hole, _ in places.append(hole) }
        asking.propose(CGRect(x: -20, y: 40, width: 900, height: 200))
        #expect(asking.hole == CGRect(x: 0, y: 40, width: 800, height: 200) && asking.isAdjusting && places == [asking.hole] && asking.subviews.count == 1)
        asking.clear()
        #expect(asking.hole == nil && !asking.isAdjusting && asking.subviews.isEmpty)
        // A capture that is only read is taken the moment the frame is drawn.
        var direct: [CGRect?] = []
        let quick = StageView(shot: Shot(image: picture(1600, 1000), scale: 2), display: CGMainDisplayID(), windows: [], isDirect: true) { _, hole in direct.append(hole) }
        quick.frame = view.frame
        quick.mouseDown(with: event(.leftMouseDown, 100, 100))
        quick.mouseDragged(with: event(.leftMouseDragged, 300, 220))
        quick.mouseUp(with: event(.leftMouseUp, 300, 220))
        #expect(direct == [CGRect(x: 100, y: 100, width: 200, height: 120)] && !quick.isAdjusting)
        // The part that was chosen comes out of the frozen picture at its full density.
        #expect(view.piece(in: CGRect(x: 500, y: 300, width: 200, height: 150))?.image.width == 400)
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

@MainActor
@Suite(.serialized)
struct RecordingTests {
    private func model(_ bench: Bench) -> (CaptureModel, ModuleContext) {
        let host = ModuleHost(root: .off)
        host.onDismiss = { bench.order.append("dismiss") }
        host.onFlash = { bench.order.append("flash") }
        host.onAnnounce = { bench.said.append($0) }
        let context = ModuleContext(host: host, directory: bench.folder, pulse: bench.pulse)
        return (CaptureModel(context: context, world: bench.world), context)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }


    @Test func oneKeyStartsARecordingOfTheDisplayAtThePointerAndEndsIt() async throws {
        let bench = Bench(), (model, context) = model(bench)
        model.start()
        let entry = try #require(context.host.shortcuts.entries.last)
        #expect(entry.title == "Start or stop recording" && entry.shortcut?.label == "⌃⌥⇧⌘A" && model.recordKeys == "⌃⌥⇧⌘A")
        model.scope = "video"
        #expect(model.scopes.map(\.title) == ["Picture", "Video"] && model.headline.title == "What should be in the movie?")

        model.toggleRecording()
        await settle { model.isRecording }
        // The panel went away first, and the display under the pointer is recorded without sound.
        #expect(bench.order.first == "dismiss" && bench.deck.takes == [Take(.display(2))])
        #expect(bench.deck.urls.map(\.lastPathComponent) == ["Recording 2026-12-20 at \(Self.hour).10.12.mp4"])
        #expect(context.notes == ["Records the screen"], "with the panel closed nothing ticks")
        // Among the recordings the running one has its own Stop; elsewhere the headline offers it.
        #expect(model.headline == Headline(title: "Recording Wide.", detail: "0:00 so far. ⌃⌥⇧⌘A ends it from any app.", isAlert: true))
        model.scope = "picture"
        #expect(model.headline == Headline(title: "Recording Wide.", detail: "0:00 so far. ⌃⌥⇧⌘A ends it from any app.", isAlert: true, offer: .init("Stop") {}))
        // Whoever pressed the keys in another app is told what is being recorded, and how to end it.
        await settle { !model.isBusy }
        #expect(bench.said == [Headline(title: "Recording Wide.", detail: "⌃⌥⇧⌘A ends it.", offer: .init("Stop") {})])
        model.scope = "video"
        // The menu bar says that a recording runs for as long as it does, and no more than that:
        // it is not drawn again every second.
        bench.clock.addTimeInterval(75)
        bench.pulse.beat()
        #expect(model.indicators == [Indicator(id: "capture.recording", text: "REC", gauge: .ring(1), isAlert: true)] && model.states.map(\.title) == ["Recording"])
        // The seconds are counted while the panel is open, from the moment it opens.
        context.watch(true)
        model.attention(true)
        #expect(model.headline.detail == "1:15 so far. ⌃⌥⇧⌘A ends it from any app.")
        bench.clock.addTimeInterval(2)
        bench.pulse.beat()
        #expect(model.states.map(\.title) == ["Recording"] && model.headline.detail == "1:17 so far. ⌃⌥⇧⌘A ends it from any app.")
        context.watch(false)
        model.attention(false)
        #expect(model.commands(matching: "").first?.title == "End the recording")
        // A second recording does not start on top of the first.
        model.record(.everything)
        #expect(bench.deck.takes.count == 1)

        model.toggleRecording()
        #expect(!model.isRecording && context.notes.isEmpty && model.indicators.isEmpty && model.states.isEmpty)
        await settle { model.headline.title == "Recording saved." }
        #expect(model.headline.detail == "0:42 · Recording 2026-12-20 at \(Self.hour).10.12.mp4" && bench.deck.stops == 1)
        model.headline.offer?.run()
        #expect(bench.revealed.map(\.lastPathComponent) == bench.deck.urls.map(\.lastPathComponent))
        // It is in the list, where it can be played and thrown away.
        await settle { model.movies.first?.facts?.seconds != nil }
        #expect(model.movies.count == 1 && model.movies[0].facts?.seconds == 42 && model.movies[0].preview != nil)
        // Not looked at again: what is known about a file that stayed the same is kept.
        let looked = bench.reels
        model.attention(true)
        model.attention(false)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(bench.reels == looked && model.movies[0].preview != nil)
        model.copyFile(model.movies[0])
        #expect(bench.files == [model.movies[0].url] && model.headline.title == "Copied.")
        model.play(model.movies[0])
        #expect(bench.played.count == 1)
        model.trash(model.movies[0])
        await settle { model.movies.isEmpty }
        model.play(CaptureItem(url: bench.deck.urls[0]))
        #expect(bench.played.count == 1 && model.headline == Headline(title: "That recording is gone.", detail: "The file was moved or deleted.", isAlert: true))
    }

    @Test func quittingWaitsUntilTheRecordingHasItsEnd() async {
        let bench = Bench(), (model, context) = model(bench)
        model.start()
        model.toggleRecording()
        await settle { model.isRecording }
        // What the registry does when the app is told to quit.
        model.stop()
        context.revoke()
        #expect(!model.isRecording && !context.host.isFinished)
        await context.host.finished()
        #expect(bench.deck.stops == 1 && context.host.isFinished)
    }

    /// The hour of the test's moment where the tests run: file names carry local time.
    private static let hour: String = {
        let format = DateFormatter()
        format.dateFormat = "HH"
        return format.string(from: Date(timeIntervalSince1970: 1_797_768_612))
    }()

    @Test func everyDisplayGetsAFileOfItsOwnAndTheSoundGoesIntoTheFirst() async throws {
        let bench = Bench(), (model, context) = model(bench)
        model.start()
        #expect(!model.settings.recordsSound, "what the Mac plays is recorded only when asked for")
        model.setRecordsSound(true)
        #expect(self.model(bench).0.settings.recordsSound, "and that is remembered")
        try #require(model.commands(matching: "").first { $0.title == "Record all displays" }).run()
        await settle { model.isRecording }
        #expect(bench.deck.takes == [Take(.display(1), hasSound: true), Take(.display(2))])
        #expect(Set(bench.deck.urls.map(\.lastPathComponent)).count == 2 && bench.deck.urls[1].lastPathComponent.hasSuffix(" 2.mp4"))
        #expect(context.notes.first == "Records 2 displays" && model.subject == "2 displays")
        model.stopRecording()
        await settle { model.headline.title == "2 recordings saved." }
        #expect(bench.deck.stops == 2)
        // One display by its name.
        try #require(model.commands(matching: "").first { $0.title == "Record Built-in" }).run()
        await settle { model.isRecording }
        #expect(bench.deck.takes.last == Take(.display(1), hasSound: true))
    }

    @Test func anAreaIsDrawnAndPutRightBeforeItIsRecorded() async throws {
        let bench = Bench(), (model, _) = model(bench)
        model.start()
        model.record(.area)
        await settle { model.isRecording }
        // Every display was frozen for the choice, and the stage was asked for a frame, not a picture.
        #expect(bench.uses == [.frame] && bench.stages[0].frozen == [1, 2] && bench.stages[0].start == .pick)
        #expect(bench.deck.takes == [Take(.area(CGRect(x: 100, y: 200, width: 640, height: 360), on: 2))] && model.subject == "an area")
        model.stopRecording()
        await settle { !model.isBusy && model.headline.title == "Recording saved." }
        // Backing out of the stage records nothing.
        bench.frame = nil
        model.record(.area)
        await settle { bench.uses.count == 2 && !model.isBusy }
        #expect(!model.isRecording && bench.deck.takes.count == 1)
    }

    @Test func aRecordingThatDoesNotStartOrEndsByItselfIsSaid() async throws {
        let bench = Bench(), (model, context) = model(bench)
        model.start()
        bench.deck.refusal = "That display is no longer connected."
        model.record(.screen)
        await settle { model.headline.isAlert }
        #expect(model.headline == Headline(title: "The recording did not start.", detail: "That display is no longer connected.", isAlert: true) && !model.isRecording)
        // Without the permission nothing is even tried, and macOS is asked.
        bench.deck.refusal = nil
        bench.studio.allowed = false
        model.record(.screen)
        #expect(bench.studio.requests == 1 && model.headline.title == "Recording needs Screen Recording." && bench.deck.takes.isEmpty)
        bench.studio.allowed = true

        // The display is unplugged in the middle of it: the file is finished all the same.
        model.record(.screen)
        await settle { model.isRecording }
        bench.deck.endByItself()
        await settle { model.headline.title == "Recording saved." }
        #expect(!model.isRecording && bench.deck.stops == 1 && context.notes.isEmpty)
        // A recording that never got a picture leaves nothing, and says so.
        bench.deck.seconds = nil
        model.record(.screen)
        await settle { model.isRecording }
        model.stopRecording()
        await settle { model.headline.title == "Nothing was recorded." }
        #expect(model.headline == Headline(title: "Nothing was recorded.", detail: "macOS handed over no picture.", isAlert: true))
    }

    @Test func switchingTheModuleOffEndsTheRecordingAndFinishesItsFile() async throws {
        let bench = Bench(), (model, context) = model(bench)
        model.start()
        model.record(.screen)
        await settle { model.isRecording }
        context.revoke()
        #expect(!model.isRecording && context.isClear)
        await settle { bench.deck.stops == 1 }
        #expect(FileManager.default.fileExists(atPath: bench.deck.urls[0].path))
    }
}
