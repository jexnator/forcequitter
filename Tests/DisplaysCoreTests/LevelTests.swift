import CoreGraphics
import Hardware
import Testing
@testable import DisplaysCore

@Suite struct LevelTests {
    private func level(_ brightness: Int, of maximum: Int = 100, shade: Double = 0) -> Level {
        Level(brightness: Reading(current: brightness, maximum: maximum), shade: shade)
    }

    @Test func oneKeyTravelsFromFullBrightnessIntoTheShadeAndBack() {
        var level = level(100), presses = 0
        while level.light > 0 {
            level = level.stepped(up: false)
            presses += 1
        }
        // Sixteen presses take the display itself to zero, like the Mac's own keys.
        #expect(presses == 16 && level.shade == 0)
        // From there the shade takes over, and stops before the picture is gone.
        for _ in 0..<40 { level = level.stepped(up: false) }
        #expect(level.light == 0 && abs(level.shade - Level.deepest) < 0.001)

        // The way back lifts the shade first and only then raises the brightness.
        for _ in 0..<15 { level = level.stepped(up: true) }
        #expect(level.light == 0 && level.shade > 0)
        level = level.stepped(up: true)
        #expect(level == self.level(0))
        level = level.stepped(up: true)
        #expect(level == self.level(6))
        for _ in 0..<40 { level = level.stepped(up: true) }
        #expect(level == self.level(100))
    }

    @Test func everyPressIsAnsweredWhateverADisplayCountsIn() {
        func stepped(_ current: Int, of maximum: Int, up: Bool, fine: Bool = false) -> Int { Reading(current: current, maximum: maximum).stepped(up: up, fine: fine).current }
        // From notch to notch, and from between two of them at least half a step.
        #expect(stepped(50, of: 100, up: true) == 56 && stepped(56, of: 100, up: false) == 50)
        #expect(stepped(64, of: 100, up: true) == 69 && stepped(64, of: 100, up: false) == 56)
        #expect(stepped(128, of: 255, up: true) == 143 && stepped(98, of: 100, up: true) == 100 && stepped(2, of: 100, up: false) == 0)
        // A quarter step, and a scale so coarse that a step would round to nothing.
        #expect(stepped(50, of: 100, up: false, fine: true) == 48)
        #expect(stepped(5, of: 10, up: true) == 6 && stepped(5, of: 10, up: true, fine: true) == 6 && stepped(6, of: 10, up: false) == 5)
        for maximum in [1, 3, 10, 16, 50, 100, 255, 1600] {
            for fine in [false, true] {
                var reading = Reading(current: maximum, maximum: maximum), presses = 0
                while reading.current > 0, presses < 100 {
                    let next = reading.stepped(up: false, fine: fine)
                    #expect(next.current < reading.current)
                    (reading, presses) = (next, presses + 1)
                }
                #expect(presses <= (fine ? 64 : 16) && reading.stepped(up: false).current == 0)
            }
        }
        // A backlight stands on every notch and every percent without rounding.
        #expect(Reading.backlight(0.4375).stepped(up: true) == .backlight(0.5) && Reading.backlight(0.5).stepped(up: true, fine: true).fraction == 0.515625)
        #expect(Reading.backlight(0.64).fraction == 0.64 && Reading.backlight(7).fraction == 1 && Reading.backlight(-1).fraction == 0)
        // A display that can only be shaded goes straight there, and has nothing above its full light.
        #expect(Level(brightness: nil).stepped(up: false).shade > 0.05 && Level(brightness: nil).stepped(up: true) == Level(brightness: nil))
    }

    @Test func oneSliderTravelsTheWholeRangeAndRestsAtTheDisplaysOwnZero() {
        let start = level(70)
        #expect(start.moved(to: 1) == level(100) && start.moved(to: 0) == level(0, shade: Level.deepest))
        // Around the mark it stays at zero, so that nobody slips into the shade without meaning to.
        for place in [Level.depth - 0.012, Level.depth, Level.depth + 0.012] { #expect(start.moved(to: place) == level(0)) }
        #expect(level(0).position == Level.depth)
        #expect(start.moved(to: 0.1).shade > 0.3 && start.moved(to: 0.1).light == 0)
        // Where a level puts the knob, the knob puts the level.
        for light in stride(from: 0, through: 100, by: 1) {
            #expect(start.moved(to: level(light).position) == level(light))
        }
        for shade in [0.1, 0.45, 0.8, Level.deepest] {
            #expect(abs(start.moved(to: level(0, shade: shade).position).shade - shade) < 0.0001)
        }
        // From left to right it only ever gets brighter.
        let way = stride(from: 0.0, through: 1, by: 0.01).map { start.moved(to: $0) }
        #expect(zip(way, way.dropFirst()).allSatisfy { $0.light <= $1.light && $0.shade >= $1.shade })
        // A display that can only be shaded uses the slider from end to end.
        let old = Level(brightness: nil)
        #expect(old.position == 1 && old.moved(to: 0).shade == Level.deepest && abs(old.moved(to: 0.5).position - 0.5) < 0.0001)
        // Out of range is the end of it, and a shade nobody can see is none.
        #expect(start.moved(to: 7) == level(100) && start.moved(to: -7).shade == Level.deepest && old.moved(to: 0.999).shade == 0)
    }

    @Test func displaysThatMoveTogetherKeepTheirDistance() {
        var convoy = Convoy(), wide = level(64), panel = Level(brightness: .backlight(1))
        func press(_ up: Bool) {
            let way = Level.stride(up: up, fine: false)
            wide = convoy.move(2, from: wide, by: way)
            panel = convoy.move(1, from: panel, by: way)
            convoy.settle()
        }
        // Down until both are dark. The darker one is there first and waits.
        for _ in 0..<11 { press(false) }
        #expect(wide.light == 0 && panel.light == 0.3125)
        for _ in 0..<5 { press(false) }
        #expect(wide.light == 0 && panel.light == 0)
        // And up again: each is back where it was, without having drifted on the way.
        for _ in 0..<16 { press(true) }
        #expect(wide == level(64) && panel.light == 1)
        // On past the end of one of them the others catch up, and come down with it from there.
        for _ in 0..<3 { press(true) }
        #expect(wide == level(83) && panel.light == 1)
        press(false)
        #expect(wide == level(77) && panel.light == 0.9375)

        // Somebody turned the wide one up on its own: what was remembered is void.
        wide = level(20)
        for _ in 0..<4 { press(false) }
        #expect(wide.light == 0)
        convoy.forget(2)
        wide = level(0)
        press(true)
        #expect(wide == level(6), "put to zero by hand, it goes up with the first press")

        // A scale too coarse for the way still gets there in the end.
        var coarse = level(5, of: 10), others = Convoy()
        for _ in 0..<16 { coarse = others.move(3, from: coarse, by: Level.stride(up: false, fine: true)) }
        #expect(coarse == level(3, of: 10) || coarse == level(2, of: 10))
        // One that can only be shaded takes the same way with its shade.
        #expect(abs(others.move(4, from: Level(brightness: nil), by: -0.5).shade - Level.deepest / 2) < 0.0001)
    }
}
