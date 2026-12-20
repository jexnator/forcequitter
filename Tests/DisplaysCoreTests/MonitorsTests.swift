import CoreGraphics
import Foundation
@testable import Hardware
import Testing
import TestSupport
@testable import DisplaysCore

@Suite struct MonitorsTests {
    private let dell = DisplayIdentity(vendor: 0x10AC, model: 0xA0E8, serial: 1)
    private let twin = DisplayIdentity(vendor: 0x10AC, model: 0xA0E8, serial: 2)
    private let old = DisplayIdentity(vendor: 0x4C2D, model: 0x0101, serial: 0)
    private let panel = DisplayIdentity(vendor: 0x0610, model: 0xA050, serial: 0)

    /// A desk as the module would find it: screens as CoreGraphics lists them, and the channels behind them.
    private func monitors(_ screens: [Screen], _ found: [DisplayBuses.Found]) -> Monitors {
        Monitors(screens: { screens }, buses: { found }, probe: { DDC(probing: $0, settle: 0) })
    }

    @Test func everyDisplayGetsTheBestWayThatWorksForIt() async {
        let speaking = FakeDisplay([.brightness: (70, 100), .contrast: (75, 100), .volume: (12, 50)])
        let lax = FakeDisplay([.brightness: (40, 255)])
        lax.dialect = .bare
        let screens = [
            Screen(id: 1, identity: panel, isBuiltin: true, isMain: true, isNative: true),
            Screen(id: 2, identity: dell),
            Screen(id: 3, identity: twin),
            Screen(id: 4, identity: old),
        ]
        let found = [
            DisplayBuses.Found(bus: lax, identity: twin),
            DisplayBuses.Found(bus: speaking, identity: dell, name: "MERIDIAN 34W"),
            // A channel with nothing on it that speaks: an adapter, or a television.
            DisplayBuses.Found(bus: FakeDisplay([:]), identity: old),
        ]
        let survey = await monitors(screens, found).survey()

        #expect(survey.map(\.reach) == [.native, .channel, .channel, .shade])
        // macOS keeps what it controls itself; nothing is read from it.
        #expect(survey[0].readings.isEmpty)
        #expect(survey[1].readings == [.brightness: Reading(current: 70, maximum: 100), .contrast: Reading(current: 75, maximum: 100),
                                       .volume: Reading(current: 12, maximum: 50)])
        #expect(survey[1].name == "MERIDIAN 34W")
        // An older display with a range of its own, no contrast, no speakers, and a looser dialect.
        #expect(survey[2].readings == [.brightness: Reading(current: 40, maximum: 255)])
        #expect(survey[3].readings.isEmpty)
    }

    @Test func aMacWithoutAnyChannelStillShadesEveryDisplay() async {
        let survey = await monitors([Screen(id: 1, identity: panel, isBuiltin: true, isNative: true), Screen(id: 2, identity: dell)], []).survey()
        #expect(survey.map(\.reach) == [.native, .shade])
    }

    @Test func channelsFindTheirDisplayByWhatItSaysAboutItself() {
        func found(_ identity: DisplayIdentity?) -> DisplayBuses.Found { .init(bus: FakeDisplay([:]), identity: identity) }
        let screens = [Screen(id: 1, identity: panel, isNative: true), Screen(id: 2, identity: dell), Screen(id: 3, identity: twin)]

        // Whatever order the channels come in, each leads to the display that carries its identity.
        #expect(Monitors.pair(screens, with: [found(twin), found(dell)]) == [2: 1, 3: 0])
        // Two displays of the same make without serial numbers are taken as they come.
        let same = [Screen(id: 2, identity: old), Screen(id: 3, identity: old)]
        #expect(Monitors.pair(same, with: [found(old), found(old)]) == [2: 0, 3: 1])
        // One display, one channel that would not say whose it is: there is only one way to pair them.
        #expect(Monitors.pair([screens[0], screens[1]], with: [found(nil)]) == [2: 0])
        // Two of each, and nobody knows which is which: better no channel than the wrong display.
        #expect(Monitors.pair(screens, with: [found(nil), found(nil)]).isEmpty)
        // A channel for a display that is not there is left alone, and macOS's own displays never get one.
        #expect(Monitors.pair([screens[0]], with: [found(panel), found(dell)]).isEmpty)
    }

    @Test func aSliderDragSendsTheLatestValueNotEveryStep() async {
        let display = FakeDisplay([.brightness: (70, 100), .volume: (10, 100)])
        let monitors = monitors([Screen(id: 2, identity: dell)], [.init(bus: display, identity: dell)])
        _ = await monitors.survey()

        // The display takes its time over the first value it gets; all the others come in meanwhile.
        let gate = DispatchSemaphore(value: 0)
        display.gate = gate
        for value in stride(from: 0, through: 60, by: 1) { monitors.set(.brightness, of: 2, to: value) }
        monitors.set(.volume, of: 2, to: 33)
        display.gate = nil
        gate.signal()
        await monitors.flush()
        #expect(display.value(.brightness) == 60 && display.value(.volume) == 33)
        // Sixty-one changes, and the display was bothered three times at most: with the value
        // it was busy with, with the latest one, and with the volume.
        #expect(display.written.count <= 3, "\(display.written)")

        // A display that is gone, or one that never had a channel, is simply not written to.
        monitors.set(.brightness, of: 9, to: 1)
        await monitors.flush()
        #expect(display.value(.brightness) == 60)
    }
}

@Suite struct KeyTests {
    @Test func oneKeyTravelsFromFullBrightnessIntoTheShadeAndBack() {
        var level = Level(brightness: 100, maximum: 100, shade: 0)
        var presses = 0
        while level.brightness > 0 {
            level = level.stepped(up: false)
            presses += 1
        }
        // Sixteen presses take the display itself to zero, like the Mac's own keys.
        #expect(presses == 17 && level.shade == 0)
        // From there the shade takes over, and stops before the picture is gone.
        for _ in 0..<40 { level = level.stepped(up: false) }
        #expect(level.brightness == 0 && abs(level.shade - Level.deepest) < 0.001)

        // The way back lifts the shade first and only then raises the brightness.
        level = level.stepped(up: true)
        #expect(level.brightness == 0 && level.shade < Level.deepest)
        for _ in 0..<16 { level = level.stepped(up: true) }
        #expect(level.shade == 0 && level.brightness == 6)
        for _ in 0..<40 { level = level.stepped(up: true) }
        #expect(level == Level(brightness: 100, maximum: 100, shade: 0))
    }

    @Test func stepsFitEveryRangeADisplayMayHave() {
        // A display that counts to 255, one that counts to 10, and quarter steps.
        #expect(Level(brightness: 128, maximum: 255, shade: 0).stepped(up: true).brightness == 144)
        #expect(Level(brightness: 5, maximum: 10, shade: 0).stepped(up: true).brightness == 6)
        #expect(Level(brightness: 5, maximum: 10, shade: 0).stepped(up: true, fine: true).brightness == 6)
        #expect(Level(brightness: 50, maximum: 100, shade: 0).stepped(up: false, fine: true).brightness == 48)
        // A display that can only be shaded has no brightness to step through.
        #expect(Level(brightness: 0, maximum: 0, shade: 0).stepped(up: false).shade > 0.05)
        #expect(Level(brightness: 0, maximum: 0, shade: 0).stepped(up: true) == Level(brightness: 0, maximum: 0, shade: 0))

        #expect(KeyRouting.volume(from: 50, maximum: 100, up: true) == 56)
        #expect(KeyRouting.volume(from: 2, maximum: 100, up: false) == 0)
        #expect(KeyRouting.volume(from: 98, maximum: 100, up: true) == 100)
        #expect(KeyRouting.volume(from: 5, maximum: 10, up: true, fine: true) == 6)
    }

    @Test func keysGoToTheDisplayTheyAreMeantFor() {
        let identity = DisplayIdentity(vendor: 1, model: 1, serial: 1)
        let native = Monitor(screen: Screen(id: 1, identity: identity, isNative: true), reach: .native)
        let dell = Monitor(screen: Screen(id: 2, identity: identity), reach: .channel,
                           readings: [.brightness: Reading(current: 70, maximum: 100), .volume: Reading(current: 10, maximum: 100)], name: "MERIDIAN 34W")
        let mute = Monitor(screen: Screen(id: 3, identity: identity), reach: .channel, readings: [.brightness: Reading(current: 70, maximum: 100)])
        let shaded = Monitor(screen: Screen(id: 4, identity: identity), reach: .shade)
        let all = [native, dell, mute, shaded]

        // The pointer decides. On the Mac's own panel the key is macOS's business.
        #expect(KeyRouting.brightnessTarget(under: 1, in: all) == nil)
        #expect(KeyRouting.brightnessTarget(under: 2, in: all)?.id == 2)
        #expect(KeyRouting.brightnessTarget(under: 4, in: all)?.id == 4)
        #expect(KeyRouting.brightnessTarget(under: nil, in: all) == nil)
        #expect(KeyRouting.brightness(under: 2, in: all, together: false) == .init(targets: [dell], passesOn: false))
        #expect(KeyRouting.brightness(under: 1, in: all, together: false) == nil)

        // Together: every display Forcequitter reaches takes the step, wherever the pointer is,
        // and the key travels on so that macOS moves its own panel by the same step.
        #expect(KeyRouting.brightness(under: 1, in: all, together: true) == .init(targets: [dell, mute, shaded], passesOn: true))
        #expect(KeyRouting.brightness(under: nil, in: all, together: true)?.targets.count == 3)
        // Lid closed: there is nothing left for macOS to move, so the key ends here.
        #expect(KeyRouting.brightness(under: 2, in: [dell, shaded], together: true) == .init(targets: [dell, shaded], passesOn: false))
        // Only the Mac's own panel: the key is none of our business.
        #expect(KeyRouting.brightness(under: 1, in: [native], together: true) == nil)
        #expect(KeyRouting.brightness(under: 1, in: [native], together: true, reachesNative: true) == nil)
        // With a way to the Mac's own panel every display takes its step here, and the key ends
        // here: which display macOS would move must not decide whether they move together.
        #expect(KeyRouting.brightness(under: 2, in: all, together: true, reachesNative: true) == .init(targets: all, passesOn: false))
        #expect(KeyRouting.brightness(under: 1, in: all, together: false, reachesNative: true) == nil)
        // The backlight goes from notch to notch, also from a place between two.
        #expect(KeyRouting.backlight(from: 0.4375, up: true) == 0.5 && KeyRouting.backlight(from: 0.4375, up: false) == 0.375)
        #expect(KeyRouting.backlight(from: 0.45, up: true) == 0.5 && KeyRouting.backlight(from: 0.45, up: false) == 0.4375)
        #expect(KeyRouting.backlight(from: 1, up: true) == 1 && KeyRouting.backlight(from: 0, up: false) == 0 && KeyRouting.backlight(from: 0.0625, up: false) == 0)
        #expect(KeyRouting.backlight(from: 0.5, up: true, fine: true) == 0.515625 && KeyRouting.backlight(from: 7, up: false) == 0.9375)

        // Volume keys only when the sound goes to a display macOS cannot turn down.
        #expect(KeyRouting.volumeTarget(for: nil, in: all) == nil)
        #expect(KeyRouting.volumeTarget(for: "MERIDIAN 34W", in: all)?.id == 2)
        // The names disagree, but only one display has speakers.
        #expect(KeyRouting.volumeTarget(for: "DisplayPort", in: all)?.id == 2)
        let second = Monitor(screen: Screen(id: 5, identity: identity), reach: .channel, readings: [.volume: Reading(current: 1, maximum: 10)], name: "LG HDR 4K")
        #expect(KeyRouting.volumeTarget(for: "DisplayPort", in: all + [second]) == nil)
        #expect(KeyRouting.volumeTarget(for: "LG HDR 4K", in: all + [second])?.id == 5)

        // The sound goes to a display without a volume of its own: its keys, and nobody else's.
        #expect(KeyRouting.volume(for: "MERIDIAN 34W", in: all, together: false) == .init(targets: [dell], passesOn: false))
        #expect(KeyRouting.volume(for: "MERIDIAN 34W", in: all + [second], together: true) == .init(targets: [dell], passesOn: false))
        // macOS sets the volume itself: the key is its business, unless every display is to follow.
        #expect(KeyRouting.volume(for: nil, in: all, together: false) == nil)
        #expect(KeyRouting.volume(for: nil, in: all + [second], together: true) == .init(targets: [dell, second], passesOn: true))
        // Together, and it is not clear which display the sound goes to: all of them, and macOS
        // is spared a key it could do nothing with.
        #expect(KeyRouting.volume(for: "DisplayPort", in: all + [second], together: true) == .init(targets: [dell, second], passesOn: false))
        // No display has a volume to set.
        #expect(KeyRouting.volume(for: nil, in: [native, mute, shaded], together: true) == nil)
    }

    @Test func aShadeIsRememberedPerDisplay() throws {
        var settings = DisplaySettings()
        let dell = DisplayIdentity(vendor: 0x10AC, model: 0xA0E8, serial: 7), other = DisplayIdentity(vendor: 0x10AC, model: 0xA0E8, serial: 8)
        #expect(!settings.usesKeys && settings.movesTogether == nil && settings.shade(for: dell) == 0)
        // Settings written before the switch existed still load.
        #expect(try JSONDecoder().decode(DisplaySettings.self, from: Data(#"{"usesKeys":true,"shades":{}}"#.utf8)).usesKeys)
        settings.setShade(0.4, for: dell)
        settings.setShade(2, for: other)
        #expect(settings.shade(for: dell) == 0.4 && settings.shade(for: other) == Level.deepest)
        settings.setShade(0, for: dell)
        #expect(settings.shades.count == 1)
        #expect(try JSONDecoder().decode(DisplaySettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func aNameIsReadFromTheDisplaysOwnDescription() {
        var edid = [UInt8](repeating: 0, count: 128)
        edid.replaceSubrange(0..<8, with: [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00])
        edid.replaceSubrange(90..<95, with: [0x00, 0x00, 0x00, 0xFC, 0x00])
        edid.replaceSubrange(95..<108, with: Array("MERIDIAN 34W\n".utf8))
        #expect(EDID.name(in: edid) == "MERIDIAN 34W")
        #expect(EDID.name(in: [UInt8](repeating: 0, count: 128)) == nil)
        #expect(EDID.name(in: Array(edid.prefix(100))) == nil)
    }
}
