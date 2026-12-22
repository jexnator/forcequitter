import CoreGraphics
import ForcequitterKit
import Foundation
import Testing
import TestSupport
@testable import Displays
@testable import DisplaysCore
@testable import Hardware
@testable import ModuleKit

@MainActor
@Suite(.serialized)
struct DisplaysModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let dell = DisplayIdentity(vendor: 0x10AC, model: 0xA0E8, serial: 1)
    private let lcd = DisplayIdentity(vendor: 0x0472, model: 0x1916, serial: 0)

    private func context() -> ModuleContext {
        ModuleContext(host: ModuleHost(root: .off), directory: directory, pulse: Pulse())
    }

    private func builtin(_ level: Double? = nil) -> Monitor {
        Monitor(screen: Screen(id: 1, identity: .init(vendor: 1, model: 1, serial: 0), isBuiltin: true, isNative: true), reach: .native,
                readings: level.map { [.brightness: .backlight($0)] } ?? [:])
    }
    private func wide(_ brightness: Int = 70) -> Monitor {
        Monitor(screen: Screen(id: 2, identity: dell, isMain: true, width: 3440, height: 1440), reach: .channel,
                readings: [.brightness: Reading(current: brightness, maximum: 100), .volume: Reading(current: 10, maximum: 50)])
    }
    private var old: Monitor { Monitor(screen: Screen(id: 3, identity: lcd, width: 1280, height: 1024), reach: .shade) }
    private let names: [CGDirectDisplayID: String] = [1: "Built-in", 2: "Wide", 3: "Old"]

    private func model(_ monitors: [Monitor], shades: [CGDirectDisplayID: Double] = [:], usesKeys: Bool = false, movesTogether: Bool = false,
                       follows: Bool = false, keysAllowed: Bool = true, backlight: Backlight = .none, context: ModuleContext? = nil) -> DisplaysModel {
        DisplaysModel(context: context ?? self.context(), fixture: .init(monitors: monitors, names: names, shades: shades, usesKeys: usesKeys, movesTogether: movesTogether,
                                                                         followsBacklight: follows, keysAllowed: keysAllowed, userName: "Ada", backlight: backlight))
    }

    /// The backlight of a panel that exists only here, and tells when it moves.
    private final class Panel: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Double
        private var listener: (@Sendable (Double) -> Void)?
        var isDeaf = false
        init(_ level: Double) { value = level }
        var level: Double { lock.withLock { value } }
        var isWatched: Bool { lock.withLock { listener != nil } }
        var backlight: Backlight {
            Backlight(level: { [self] _ in level }, set: { [self] _, level in
                guard !isDeaf else { return false }
                // It says so for every change, also for those made here.
                move(to: level)
                return true
            }, tells: true, watch: { [self] _, onChange in
                lock.withLock { listener = onChange }
                return { [self] in lock.withLock { listener = nil } }
            })
        }
        func move(to level: Double) {
            lock.withLock {
                value = level
                return listener
            }?(level)
        }
    }

    private func light(_ model: DisplaysModel, _ index: Int = 0) -> Int? { model.monitors[index].readings[.brightness]?.current }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theHeadlineExplainsTheSliderOrSaysWhatIsMissing() throws {
        #expect(model([builtin(0.5)]).headline == Headline(title: "How bright, Ada?", detail: "Left of the mark it gets darker than macOS allows."))
        #expect(model([wide(), builtin(0.5)], usesKeys: true).headline.detail == "Left of the mark it gets darker than a display can by itself.")
        // The keys of the Mac could do this too: said until they do.
        let quiet = model([wide(), builtin()])
        #expect(quiet.headline.detail == "The keys of your Mac can do this too.")
        try #require(quiet.headline.offer).run()
        #expect(quiet.usesKeys && quiet.headline.offer == nil)
        // The keys are wanted and macOS has not handed them over: say so, and offer the way there.
        let waiting = model([wide()], usesKeys: true, keysAllowed: false)
        #expect(waiting.keysNeedPermission && waiting.headline.offer?.title == "Allow")
        #expect(!model([wide()], usesKeys: false, keysAllowed: false).keysNeedPermission)
        // Typing here has nothing to search, so it goes to the palette.
        #expect(!waiting.isSearchable)
    }

    @Test func aSliderChangesWhatIsShownAtOnce() {
        let panel = Panel(0.5), model = model([wide(), old, builtin(0.5)], backlight: panel.backlight)
        model.move(wide(), to: Level(brightness: Reading(current: 40, maximum: 100)).position)
        #expect(light(model) == 40 && model.level(of: wide()).light == 0.4)
        // Down to the mark, and past it into the shade. The other displays stay where they are.
        model.move(wide(), to: Level.depth)
        #expect(light(model) == 0 && model.shade(of: wide()) == 0)
        model.move(wide(), to: 0)
        #expect(light(model) == 0 && model.shade(of: wide()) == Level.deepest && model.shade(of: old) == 0 && panel.level == 0.5)
        // The Mac's own panel has the same slider.
        model.move(builtin(), to: 1)
        #expect(panel.level == 1 && light(model, 2) == 1600)
        model.move(builtin(), to: 0)
        #expect(panel.level == 0 && model.shade(of: builtin()) == Level.deepest)
        // One that takes no orders uses its slider for the shade alone.
        model.move(old, to: 0.5)
        #expect(abs(model.shade(of: old) - 0.45) < 0.001 && model.monitors[1].readings.isEmpty)
        // A panel that does not take the value: nothing is shown that is not so.
        panel.isDeaf = true
        model.move(builtin(), to: 1)
        #expect(panel.level == 0 && light(model, 2) == 0)

        // A scale that does not end at a hundred, and values outside of it.
        model.set(.volume, of: wide(), to: 0.5)
        #expect(model.monitors[0].readings[.volume]?.current == 25)
        model.set(.volume, of: wide(), to: 7)
        #expect(model.monitors[0].readings[.volume]?.current == 50)
        // A display without the setting is left alone.
        model.set(.contrast, of: wide(), to: 0.5)
        #expect(model.monitors[0].readings[.contrast] == nil)
    }

    @Test func aSliderTakesTheOthersAlongAndKeepsTheirDistance() {
        let panel = Panel(1), model = model([wide(64), old, builtin(1)], movesTogether: true, backlight: panel.backlight)
        func place(_ brightness: Int) -> Double { Level(brightness: Reading(current: brightness, maximum: 100)).position }
        for brightness in stride(from: 63, through: 34, by: -1) { model.move(wide(), to: place(brightness)) }
        #expect(light(model) == 34 && panel.level == 0.7 && abs(model.level(of: old).light - 0.7) < 0.001)
        // On past the end of the display that is dragged: the others wait at theirs until it is back.
        model.move(builtin(), to: Level(brightness: .backlight(0.2)).position)
        #expect(light(model) == 0 && panel.level == 0.2 && model.shade(of: wide()) == 0, "the shade waits for a hand that goes there")
        model.move(builtin(), to: Level(brightness: .backlight(1)).position)
        #expect(light(model) == 64 && panel.level == 1)
        model.commit()
        // Below zero the shade takes over, for every display that is down as well.
        model.move(wide(), to: Level.depth)
        model.move(builtin(), to: Level.depth)
        model.move(builtin(), to: 0)
        #expect(model.shade(of: wide()) == Level.deepest && model.shade(of: builtin()) == Level.deepest)
        model.move(builtin(), to: Level.depth)
        #expect(model.shade(of: wide()) == 0 && model.shade(of: builtin()) == 0)
    }

    @Test func everyShadeIsAStateThatCanBeEnded() throws {
        let model = model([wide(0), old, builtin()], shades: [2: 0.45])
        #expect(model.states.map(\.title) == ["Wide dimmed 45 %"])
        model.setShade(0.3, of: old)
        model.setShade(5, of: builtin())
        #expect(model.states.map(\.title) == ["Wide dimmed 45 %", "Old dimmed 30 %", "Built-in dimmed 90 %"])
        // One chip ends one shade.
        try #require(model.states.first).end()
        #expect(model.shade(of: wide()) == 0 && model.states.count == 2)
        model.stopDimming()
        #expect(model.states.isEmpty && model.shades.isEmpty)
    }

    @Test func aKeyStepsThroughTheDisplayAndThenIntoTheShade() {
        let model = model([wide(6), old])
        model.step([wide()], up: false)
        #expect(light(model) == 0 && model.shade(of: wide()) == 0)
        model.step([wide()], up: false)
        #expect(light(model) == 0 && model.shade(of: wide()) > 0.05)
        model.step([wide()], up: true)
        model.step([wide()], up: true)
        #expect(light(model) == 6 && model.shade(of: wide()) == 0)
        // A display that can only be shaded goes straight there.
        model.step([old], up: false)
        #expect(model.shade(of: old) > 0.05)
        // The keys on a slider move what the slider moves.
        model.nudge(wide(), up: true)
        let shade = model.shade(of: old)
        #expect(light(model) == 13 && shade > 0.05)
        model.toggleTogether()
        model.nudge(wide(), up: true)
        #expect(light(model) == 19 && model.shade(of: old) < shade)
    }

    @Test func oneKeyPressCanMoveEveryDisplayTogether() throws {
        let model = model([wide(70), old], usesKeys: true)
        // As it was: only the display under the pointer moves, and the key ends here.
        #expect(model.brightnessKey(up: false, pointer: wide().id))
        #expect(light(model) == 63 && model.shade(of: old) == 0)
        #expect(!model.brightnessKey(up: false, pointer: 999), "a display that is not ours lets the key pass")

        model.toggleTogether()
        #expect(model.movesTogether)
        // Wherever the pointer is: both take the step, each in its own way.
        #expect(model.brightnessKey(up: false, pointer: 999))
        #expect(light(model) == 57 && model.shade(of: old) > 0.05)
        // The release of the key changes nothing, and is treated like the press.
        #expect(model.brightnessKey(up: false, pointer: 999, isPress: false) && light(model) == 57)
        #expect(model.brightnessKey(up: true, pointer: nil))
        #expect(light(model) == 63 && model.shade(of: old) == 0)

        try #require(model.commands(matching: "").first { $0.title == "Move displays one at a time" }).run()
        #expect(!model.movesTogether)
        // With a single display there is nothing to move together.
        #expect(!self.model([wide()]).commands(matching: "").contains { $0.id == "displays.together" })
    }

    @Test func togetherAlsoMovesTheMacsOwnPanelWithoutLeavingItToMacOS() {
        let panel = Panel(0.4375)
        let model = model([wide(70), old, builtin(0.4375)], usesKeys: true, backlight: panel.backlight)
        // One display at a time: on the Mac's own panel the key is macOS's business, and nothing is touched.
        #expect(!model.brightnessKey(up: true, pointer: 1) && panel.level == 0.4375)
        model.toggleTogether()
        // Together: all three take the step here, each in its own way, and the key ends here,
        // whichever display the pointer is on and whichever keyboard the key came from.
        #expect(model.brightnessKey(up: false, pointer: 1))
        #expect(panel.level == 0.375 && light(model) == 64 && model.shade(of: old) > 0.05)
        #expect(model.brightnessKey(up: true, pointer: 999) && panel.level == 0.4375 && light(model) == 70)
        #expect(model.brightnessKey(up: true, pointer: nil, isPress: false) && panel.level == 0.4375, "the release moves nothing")
        // A quarter step with the same keys as on the Mac.
        #expect(model.brightnessKey(up: true, fine: true, pointer: nil) && panel.level == 0.453125)

        // The light went down with the sun, and macOS moved the panel itself: the step starts from there.
        panel.move(to: 0.25)
        #expect(model.brightnessKey(up: true, pointer: nil) && panel.level == 0.3125)
        // The shade comes only once every display is down, and on every one that has a light of its own.
        for _ in 0..<5 { _ = model.brightnessKey(up: false, pointer: nil) }
        #expect(panel.level == 0 && light(model) ?? 0 > 0 && model.shade(of: builtin()) == 0)
        for _ in 0..<20 { _ = model.brightnessKey(up: false, pointer: nil) }
        #expect(light(model) == 0 && model.shade(of: wide()) > 0 && model.shade(of: builtin()) == model.shade(of: wide()))

        // A Mac that does not say where its panel stands: the key is handed on, and macOS takes the step as before.
        let silent = self.model([wide(70), builtin()], usesKeys: true, movesTogether: true)
        #expect(!silent.brightnessKey(up: false, pointer: 999) && light(silent) == 63)
        // A panel that does not take the value: the other displays still move.
        let deaf = Panel(0.5)
        deaf.isDeaf = true
        let stubborn = self.model([wide(70), builtin(0.5)], usesKeys: true, movesTogether: true, backlight: deaf.backlight)
        #expect(stubborn.brightnessKey(up: false, pointer: 999) && deaf.level == 0.5 && light(stubborn) == 64)
    }

    @Test func theOthersFollowTheBuiltInDisplayWhenAskedTo() async throws {
        let panel = Panel(0.8), context = context()
        let model = model([wide(64), old, builtin(0.8)], backlight: panel.backlight, context: context)
        // Nothing listens until somebody looks. Then its slider follows, and nothing else does.
        #expect(!panel.isWatched && context.notes.isEmpty && model.canFollowBacklight)
        model.attention(true)
        #expect(panel.isWatched && context.notes == ["Follows the backlight macOS sets"])
        panel.move(to: 0.7)
        await settle { model.level(of: builtin()).light == 0.7 }
        #expect(model.level(of: builtin()).light == 0.7 && light(model) == 64)
        model.attention(false)
        #expect(!panel.isWatched && context.notes.isEmpty)

        // Asked to: it goes on listening with the panel closed, and the others keep their distance.
        try #require(model.commands(matching: "").first { $0.title == "Follow the built-in display" }).run()
        #expect(model.followsBacklight && panel.isWatched)
        for percent in stride(from: 69, through: 20, by: -1) { panel.move(to: Double(percent) / 100) }
        await settle { light(model) == 14 }
        #expect(light(model) == 14 && abs(model.level(of: old).light - 0.5) < 0.01)
        // Darker than the others can go along, and back: they are where they were.
        panel.move(to: 0)
        await settle { light(model) == 0 }
        #expect(light(model) == 0 && model.shade(of: wide()) == 0, "following never brings on the shade of a display that has a light of its own")
        panel.move(to: 0.7)
        await settle { light(model) == 64 }
        #expect(light(model) == 64)

        // It leads whatever moves it, also the slider here. That comes back as an echo, which
        // moves nothing a second time.
        model.move(builtin(), to: Level(brightness: .backlight(0.6)).position)
        #expect(panel.level == 0.6 && light(model) == 54)
        try await Task.sleep(for: .milliseconds(200))
        #expect(light(model) == 54)
        // A real change right after it is not lost, only a moment later.
        panel.move(to: 0.5)
        await settle { light(model) == 44 }
        #expect(light(model) == 44)
        model.nudge(builtin(), up: true)
        #expect(panel.level == 0.5625 && light(model) == 50)
        try #require(model.commands(matching: "bri 60").first { $0.title == "Set Built-in to 60 %" }).run()
        #expect(panel.level == 0.6 && light(model) == 54)
        // One that follows can still be set on its own, and keeps that distance from then on.
        model.move(wide(), to: Level(brightness: Reading(current: 80, maximum: 100)).position)
        #expect(panel.level == 0.6 && light(model) == 80)
        panel.move(to: 0.5)
        await settle { light(model) == 70 }
        #expect(light(model) == 70)

        model.toggleFollowing()
        #expect(!panel.isWatched)
        weak let gone = model
        #expect(gone != nil)
        // Without a second display, or without macOS telling, there is nothing to follow.
        #expect(!self.model([builtin(0.5)], backlight: panel.backlight).canFollowBacklight && !self.model([wide(), builtin(0.5)]).canFollowBacklight)
    }

    @Test func theVolumeKeysMoveADisplaysOwnVolumeWhenAskedTo() {
        let model = model([wide(70), old], usesKeys: true)
        func volume() -> Int? { model.monitors[0].readings[.volume]?.current }
        let start = volume(), louder = 13
        // macOS sets the volume itself and the displays are not asked to follow: the key passes untouched.
        #expect(start == 10 && !model.volumeKey(.volumeUp, output: nil) && volume() == start)
        // The sound goes to the display, which macOS cannot turn up: the key acts there and ends here.
        #expect(model.volumeKey(.volumeUp, output: "Wide") && volume() == louder)
        #expect(model.volumeKey(.volumeDown, output: "Wide") && volume() == 9)
        // The release changes nothing and is treated like the press.
        #expect(model.volumeKey(.volumeDown, output: "Wide", isPress: false) && volume() == 9)

        model.toggleTogether()
        // Together: the display's own volume follows, and the key travels on to macOS as well.
        #expect(!model.volumeKey(.volumeUp, output: nil) && volume() == louder)
        #expect(!model.volumeKey(.volumeDown, output: nil, isPress: false) && volume() == louder)
        // Mute follows what macOS is about to do, so the two never end up one silent and one loud.
        #expect(!model.volumeKey(.mute, output: nil, isMuted: false) && volume() == 0)
        #expect(!model.volumeKey(.mute, output: nil, isMuted: false) && volume() == 0, "macOS mutes, and the display is silent already")
        #expect(!model.volumeKey(.mute, output: nil, isMuted: true) && volume() == louder)
        // On its own the display toggles between silence and where it was.
        #expect(model.volumeKey(.mute, output: "Wide") && volume() == 0 && model.volumeKey(.mute, output: "Wide") && volume() == louder)
    }

    @Test func thePaletteSetsABrightnessReadFromTheQuery() throws {
        let panel = Panel(0.5), model = model([wide(), old, builtin(0.5)], shades: [2: 0.4], backlight: panel.backlight)
        let answers = model.commands(matching: "bri 40").filter(\.isAnswer)
        #expect(answers.map(\.title) == ["Set all displays to 40 %", "Set Wide to 40 %", "Set Built-in to 40 %"])
        try #require(answers.last).run()
        #expect(panel.level == 0.4 && light(model) == 70)
        // A value that was asked for is not left under a shade.
        try #require(answers.first).run()
        #expect(light(model) == 40 && panel.level == 0.4 && model.shade(of: wide()) == 0)
        // One display needs no "all".
        #expect(self.model([wide()]).commands(matching: "bri 40").filter(\.isAnswer).map(\.title) == ["Set Wide to 40 %"])

        #expect(model.commands(matching: "").map(\.title) == ["Brighter: all displays", "Darker: all displays", "Brighter: Wide", "Darker: Wide", "Brighter: Old", "Darker: Old",
                                                              "Brighter: Built-in", "Darker: Built-in", "Use the Mac keys for external displays", "Move all displays together",
                                                              "Follow the built-in display"])
        try #require(model.commands(matching: "").first).run()
        #expect(light(model) == 46 && panel.level == 0.4625)
        // While they move together there is one pair for all of them.
        model.toggleTogether()
        #expect(model.commands(matching: "").map(\.title).filter { $0.contains(": ") } == ["Brighter: all displays", "Darker: all displays"])
        model.toggleTogether()
        model.setShade(0.2, of: old)
        #expect(model.commands(matching: "").contains { $0.title == "Stop dimming" })
        try #require(model.commands(matching: "").first { $0.title == "Use the Mac keys for external displays" }).run()
        #expect(model.usesKeys && model.commands(matching: "").contains { $0.title == "Give the brightness keys back to macOS" })
        // The Mac alone: its keys are macOS's business.
        #expect(self.model([builtin(0.5)]).commands(matching: "").map(\.title) == ["Brighter: Built-in", "Darker: Built-in"])
    }

    @Test func displaysOfTheSameNameAreToldApartByWhereTheyStand() {
        func twin(_ id: CGDirectDisplayID, x: Int) -> Monitor { Monitor(screen: Screen(id: id, identity: dell, x: x), reach: .shade) }
        let row = [twin(4, x: 1920), twin(5, x: -1920), twin(6, x: 0)]
        #expect(row.map { DisplayCard.whereabouts($0, among: row) } == ["On the right", "On the left", "In the middle"])
        #expect(DisplayCard.whereabouts(row[0], among: [row[0]]) == nil)
    }

    @Test func aLiveModelAsksTheDisplaysAndWritesThroughTheirChannel() async throws {
        let display = FakeDisplay([.brightness: (70, 100), .contrast: (75, 100)])
        // Numbers no display has: a real one of the same number would lend the model its name.
        let screens = [Screen(id: 90_002, identity: dell, isMain: true), Screen(id: 90_003, identity: lcd)]
        let engine = Monitors(screens: { screens }, buses: { [.init(bus: display, identity: self.dell, name: "MERIDIAN 34W")] }, probe: { DDC(probing: $0, settle: 0) },
                              backlight: .none)
        let context = context()
        var model: DisplaysModel? = DisplaysModel(context: context, fixture: nil, engine: engine)
        #expect(model?.isLooking == true)
        model?.start()
        #expect(context.notes == ["Follows display changes"])
        await settle { model?.isLooking == false }
        #expect(model?.monitors.map(\.reach) == [.channel, .shade])
        #expect(model?.name(of: try #require(model?.monitors.first)) == "MERIDIAN 34W")

        // A drag: shown at once, sent as fast as the display takes it.
        let dell = try #require(model?.monitors.first), old = try #require(model?.monitors.last)
        for step in 1...30 { model?.move(dell, to: Level(brightness: Reading(current: 70 - step, maximum: 100)).position) }
        #expect(model?.monitors[0].readings[.brightness]?.current == 40)
        await engine.flush()
        #expect(display.value(.brightness) == 40)

        // A look that began before the drag comes back after it: what the slider says is newer.
        let gate = DispatchSemaphore(value: 0)
        display.gate = gate
        model?.move(dell, to: 1)
        model?.attention(true)
        model?.move(dell, to: Level(brightness: Reading(current: 55, maximum: 100)).position)
        display.gate = nil
        gate.signal()
        await engine.flush()
        try await Task.sleep(for: .milliseconds(30))
        #expect(model?.monitors[0].readings[.brightness]?.current == 55)
        model?.attention(false)

        // The shade of a display is remembered by what the display is, not by where it is plugged in.
        model?.setShade(0.3, of: old, isFinal: false)
        #expect(Store<DisplaySettings>(file: directory.appending(path: "displays.json")).load() == nil)
        model?.commit()
        var stored = DisplaySettings()
        stored.setShade(0.3, for: lcd)
        #expect(Store<DisplaySettings>(file: directory.appending(path: "displays.json")).load() == stored)

        model?.stop()
        weak let gone = model
        model = nil
        context.revoke()
        #expect(gone == nil && context.isClear)

        // The next launch brings the shade back for the display it belongs to.
        let again = DisplaysModel(context: self.context(), fixture: nil, engine: engine)
        again.start()
        await settle { !again.isLooking }
        #expect(again.shade(of: old) == 0.3 && again.states.count == 1)
        try? FileManager.default.removeItem(at: directory)
    }
}
