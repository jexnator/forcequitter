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

    private var builtin: Monitor {
        Monitor(screen: Screen(id: 1, identity: .init(vendor: 1, model: 1, serial: 0), isBuiltin: true, isNative: true), reach: .native)
    }
    private func wide(_ brightness: Int = 70) -> Monitor {
        Monitor(screen: Screen(id: 2, identity: dell, isMain: true, width: 3440, height: 1440), reach: .channel,
                readings: [.brightness: Reading(current: brightness, maximum: 100), .volume: Reading(current: 10, maximum: 50)])
    }
    private var old: Monitor { Monitor(screen: Screen(id: 3, identity: lcd, width: 1280, height: 1024), reach: .shade) }
    private let names: [CGDirectDisplayID: String] = [1: "Built-in", 2: "Wide", 3: "Old"]

    private func model(_ monitors: [Monitor], shades: [CGDirectDisplayID: Double] = [:], usesKeys: Bool = false, keysAllowed: Bool = true) -> DisplaysModel {
        DisplaysModel(context: context(), fixture: .init(monitors: monitors, names: names, shades: shades, usesKeys: usesKeys, keysAllowed: keysAllowed, userName: "Ada"))
    }

    @Test func theHeadlineSaysHowEachDisplayIsReached() {
        #expect(model([builtin]).headline.detail == "macOS sets this display itself. Extra dim goes below its minimum.")
        #expect(model([wide(), builtin]).headline == Headline(title: "How bright, Ada?", detail: "Wide answers on its control channel."))
        #expect(model([old, builtin]).headline.detail == "Old has no control channel. A shade dims it.")
        #expect(model([wide(), old, builtin]).headline.detail == "1 of 2 external displays answer on their control channel.")
        // The keys are wanted and macOS has not handed them over: say so, and offer the way there.
        let waiting = model([wide()], usesKeys: true, keysAllowed: false)
        #expect(waiting.keysNeedPermission && waiting.headline.offer?.title == "Allow")
        #expect(!model([wide()], usesKeys: false, keysAllowed: false).keysNeedPermission)
        // Typing here has nothing to search, so it goes to the palette.
        #expect(!waiting.isSearchable)
    }

    @Test func aSliderChangesWhatIsShownAtOnce() {
        let model = model([wide(), old, builtin])
        model.set(.brightness, of: wide(), to: 0.4)
        #expect(model.monitors[0].readings[.brightness] == Reading(current: 40, maximum: 100))
        #expect(model.fraction(.brightness, of: wide()) == 0.4)
        // A scale that does not end at a hundred, and values outside of it.
        model.set(.volume, of: wide(), to: 0.5)
        #expect(model.monitors[0].readings[.volume]?.current == 25)
        model.set(.volume, of: wide(), to: 7)
        #expect(model.monitors[0].readings[.volume]?.current == 50)
        // A display without the setting is left alone.
        model.set(.contrast, of: wide(), to: 0.5)
        model.set(.brightness, of: old, to: 0.5)
        #expect(model.monitors[0].readings[.contrast] == nil && model.monitors[1].readings.isEmpty)
    }

    @Test func everyShadeIsAStateThatCanBeEnded() throws {
        let model = model([wide(0), old, builtin], shades: [2: 0.45])
        #expect(model.states.map(\.title) == ["Wide dimmed 45 %"])
        model.setShade(0.3, of: old)
        model.setShade(5, of: builtin)
        #expect(model.states.map(\.title) == ["Wide dimmed 45 %", "Old dimmed 30 %", "Built-in dimmed 90 %"])
        // One chip ends one shade.
        try #require(model.states.first).end()
        #expect(model.shade(of: wide()) == 0 && model.states.count == 2)
        model.stopDimming()
        #expect(model.states.isEmpty && model.shades.isEmpty)
    }

    @Test func aKeyStepsThroughTheDisplayAndThenIntoTheShade() {
        let model = model([wide(6), old])
        model.step(wide(), up: false)
        #expect(model.monitors[0].readings[.brightness]?.current == 0 && model.shade(of: wide()) == 0)
        model.step(wide(), up: false)
        #expect(model.monitors[0].readings[.brightness]?.current == 0 && model.shade(of: wide()) > 0.05)
        model.step(wide(), up: true)
        model.step(wide(), up: true)
        #expect(model.monitors[0].readings[.brightness]?.current == 6 && model.shade(of: wide()) == 0)
        // A display that can only be shaded goes straight there.
        model.step(old, up: false)
        #expect(model.shade(of: old) > 0.05)
    }

    @Test func oneKeyPressCanMoveEveryDisplayTogether() throws {
        let model = model([wide(70), old], usesKeys: true)
        // As it was: only the display under the pointer moves, and the key ends here.
        #expect(model.brightnessKey(up: false, pointer: wide().id))
        #expect(model.monitors[0].readings[.brightness]?.current == 64 && model.shade(of: old) == 0)
        #expect(!model.brightnessKey(up: false, pointer: 999), "a display that is not ours lets the key pass")

        model.toggleTogether()
        #expect(model.movesTogether)
        // Wherever the pointer is: both take the step, each in its own way.
        #expect(model.brightnessKey(up: false, pointer: 999))
        #expect(model.monitors[0].readings[.brightness]?.current == 58 && model.shade(of: old) > 0.05)
        // The release of the key changes nothing, and is treated like the press.
        #expect(model.brightnessKey(up: false, pointer: 999, isPress: false) && model.monitors[0].readings[.brightness]?.current == 58)
        #expect(model.brightnessKey(up: true, pointer: nil))
        #expect(model.monitors[0].readings[.brightness]?.current == 64 && model.shade(of: old) == 0)

        try #require(model.commands(matching: "").first { $0.title == "Brightness keys: the display under the pointer" }).run()
        #expect(!model.movesTogether)
        // Without the keys the switch is not offered at all.
        #expect(!self.model([wide()]).commands(matching: "").contains { $0.id == "displays.together" })
    }

    @Test func thePaletteSetsABrightnessReadFromTheQuery() throws {
        let model = model([wide(), old, builtin])
        #expect(DisplaysModel.brightness(in: "bri 40") == 40)
        #expect(DisplaysModel.brightness(in: "Brightness 100%") == 100)
        #expect(DisplaysModel.brightness(in: "bright 5 %") == 5)
        // A bare number, a number out of range or another word is nobody's brightness.
        for query in ["40", "bri 140", "b 40", "volume 40", "bri", "bri forty", "bri 40 60"] {
            #expect(DisplaysModel.brightness(in: query) == nil, "\(query)")
        }

        let answers = model.commands(matching: "bri 40").filter(\.isAnswer)
        #expect(answers.map(\.title) == ["Set Wide to 40 %"])
        try #require(answers.first).run()
        #expect(model.monitors[0].readings[.brightness]?.current == 40)

        let titles = model.commands(matching: "").map(\.title)
        #expect(titles == ["Brighter: Wide", "Darker: Wide", "Brighter: Old", "Darker: Old", "Use the Mac keys for external displays"])
        model.setShade(0.2, of: old)
        #expect(model.commands(matching: "").contains { $0.title == "Stop dimming" })
        try #require(model.commands(matching: "").first { $0.title == "Use the Mac keys for external displays" }).run()
        #expect(model.usesKeys && model.commands(matching: "").contains { $0.title == "Give the brightness keys back to macOS" })
    }

    @Test func aLiveModelAsksTheDisplaysAndWritesThroughTheirChannel() async throws {
        let display = FakeDisplay([.brightness: (70, 100), .contrast: (75, 100)])
        let screens = [Screen(id: 2, identity: dell, isMain: true), Screen(id: 3, identity: lcd)]
        let engine = Monitors(screens: { screens }, buses: { [.init(bus: display, identity: self.dell, name: "MERIDIAN 34W")] }, probe: { DDC(probing: $0, settle: 0) })
        let context = context()
        var model: DisplaysModel? = DisplaysModel(context: context, fixture: nil, engine: engine)
        #expect(model?.isLooking == true)
        model?.start()
        #expect(context.notes == ["Follows display changes"])
        for _ in 0..<200 where model?.isLooking == true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model?.monitors.map(\.reach) == [.channel, .shade])
        #expect(model?.name(of: try #require(model?.monitors.first)) == "MERIDIAN 34W")

        // A drag: shown at once, sent as fast as the display takes it.
        let dell = try #require(model?.monitors.first), old = try #require(model?.monitors.last)
        for step in 1...30 { model?.set(.brightness, of: dell, to: Double(70 - step) / 100) }
        #expect(model?.monitors[0].readings[.brightness]?.current == 40)
        await engine.flush()
        #expect(display.value(.brightness) == 40)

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
        for _ in 0..<200 where again.isLooking { try await Task.sleep(for: .milliseconds(5)) }
        #expect(again.shade(of: old) == 0.3 && again.states.count == 1)
        try? FileManager.default.removeItem(at: directory)
    }
}
