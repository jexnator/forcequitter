import Foundation
import Testing
import TestSupport
@testable import Hardware

@Suite struct DDCTests {
    private func channel(_ display: FakeDisplay, _ dialect: DDC.Dialect = .standard) -> DDC {
        DDC(bus: display, dialect: dialect, settle: 0)
    }

    @Test func requestsAreSignedTheWayTheStandardSpellsItOut() {
        // The textbook packet for "what is your brightness": 6E 51 82 01 10 AC.
        #expect(DDC.sign([0x82, 0x01, 0x10], seed: DDC.Dialect.standard.seed) == [0x82, 0x01, 0x10, 0xAC])
        #expect(DDC.sign([0x82, 0x01, 0x10], seed: DDC.Dialect.bare.seed) == [0x82, 0x01, 0x10, 0xFD])
    }

    @Test func aDisplayReportsItsSettings() {
        let display = FakeDisplay([.brightness: (70, 100), .contrast: (75, 100), .volume: (12, 50)])
        #expect(channel(display).get(.brightness) == Reading(current: 70, maximum: 100))
        #expect(channel(display).get(.contrast) == Reading(current: 75, maximum: 100))
        #expect(channel(display).get(.volume) == Reading(current: 12, maximum: 50))
    }

    @Test func aSettingTheDisplayDoesNotHaveIsNoSetting() {
        // No speakers: the display answers "unsupported". Others answer with a maximum of zero.
        #expect(channel(FakeDisplay([.brightness: (70, 100)])).get(.volume) == nil)
        #expect(channel(FakeDisplay([.brightness: (70, 100), .volume: (0, 0)])).get(.volume) == nil)
        // A value above its own maximum is cut back to it.
        #expect(channel(FakeDisplay([.brightness: (300, 100)])).get(.brightness) == Reading(current: 100, maximum: 100))
    }

    @Test func noiseIsRetriedAndNeverBelieved() {
        let display = FakeDisplay([.brightness: (70, 100)])
        display.noise = 2
        #expect(channel(display).get(.brightness) == Reading(current: 70, maximum: 100))
        display.noise = 3
        #expect(channel(display).get(.brightness) == nil)

        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x46]
        reply.append(reply.reduce(0x50, ^))
        #expect(DDC.parse(reply, for: .brightness) == Reading(current: 70, maximum: 100))
        // The answer to another question, a flipped bit, a short read: none of them is a value.
        #expect(DDC.parse(reply, for: .contrast) == nil)
        #expect(DDC.parse(reply.dropLast() + [reply[10] ^ 1], for: .brightness) == nil)
        #expect(DDC.parse(Array(reply.dropLast()), for: .brightness) == nil)
        #expect(DDC.parse([UInt8](repeating: 0, count: 11), for: .brightness) == nil)
    }

    @Test func probingFindsTheDialectADisplayUnderstands() {
        let strict = FakeDisplay([.brightness: (70, 100)])
        #expect(DDC(probing: strict, settle: 0)?.dialect == .standard)

        let lax = FakeDisplay([.brightness: (70, 100)])
        lax.dialect = .bare
        #expect(DDC(probing: lax, settle: 0)?.dialect == .bare)

        // An adapter or a television with nothing behind the control address: no channel.
        #expect(DDC(probing: FakeDisplay([:]), settle: 0) == nil)
    }

    @Test func writesGoThroughDespiteAStubbornBus() {
        let display = FakeDisplay([.brightness: (70, 100)])
        #expect(channel(display).set(.brightness, to: 40))
        #expect(display.value(.brightness) == 40)

        display.deaf = 2
        #expect(channel(display).set(.brightness, to: 55))
        #expect(display.value(.brightness) == 55)
        display.deaf = 3
        #expect(!channel(display).set(.brightness, to: 60))
        #expect(display.value(.brightness) == 55)

        // Values are sent as sixteen bits, whatever comes in.
        #expect(channel(display).set(.brightness, to: -5) && display.written.last?.value == 0)
        #expect(channel(display).set(.brightness, to: 1_000_000) && display.written.last?.value == 65_535)
    }

    @Test func aDisplayIsKnownByItsEDID() {
        let edid: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x10, 0xAC, 0xE8, 0xA0, 0x4C, 0x37, 0x39, 0x30]
        #expect(DisplayIdentity(edid: edid) == DisplayIdentity(vendor: 0x10AC, model: 0xA0E8, serial: 0x3039_374C))
        #expect(DisplayIdentity(edid: [UInt8](repeating: 0, count: 16)) == nil)
        #expect(DisplayIdentity(edid: Array(edid.prefix(12))) == nil)
    }
}
