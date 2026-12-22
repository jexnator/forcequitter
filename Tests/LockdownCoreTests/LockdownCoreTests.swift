import ForcequitterKit
import Foundation
import Testing
import TestSupport
@testable import LockdownCore

/// A Wi-Fi switch that exists only here.
private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var wifi = true
    var isStuck = false
    var hasWifi = true

    var isOn: Bool { lock.withLock { wifi } }

    var run: Shield.Runner {
        { _, arguments, _ in
            self.lock.withLock {
                switch arguments {
                case ["-listallhardwareports"]:
                    return (0, "\nHardware Port: Ethernet\nDevice: en5\n" + (self.hasWifi ? "\nHardware Port: Wi-Fi\nDevice: en0\nEthernet Address: 00:00:00:00:00:00\n" : ""))
                case ["-getairportpower", "en0"]: return (0, "Wi-Fi Power (en0): \(self.wifi ? "On" : "Off")\n")
                case ["-setairportpower", "en0", "off"], ["-setairportpower", "en0", "on"]:
                    if self.isStuck { return (0, "") }
                    self.wifi = arguments[2] == "on"
                default: return (1, "unexpected: \(arguments)")
                }
                return (0, "")
            }
        }
    }
}

@Suite(.serialized)
struct ShieldTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func shield(_ machine: FakeFilter) -> Shield {
        Shield(run: machine.run, base: { FakeFilter.base }, directory: directory)
    }

    private var token: String { directory.appending(path: "\(Identity.helper).pf-token").path }

    @Test func theBlockGoesUpInOrderIsCheckedAndComesDownTheSameWay() {
        let machine = FakeFilter(), shield = shield(machine)
        #expect(!shield.isUp)
        #expect(shield.raise() == ShieldReport(isUp: true) && shield.isUp)
        // In this order: the rules into their own set, the set hooked in, the filter switched on.
        #expect(machine.log.filter { !$0.contains(" -s ") } == ["pfctl -a \(Shield.anchor) -f -", "pfctl -f -", "pfctl -E"])
        // Hooked in after the system's own filter rules, before anything is loaded.
        #expect(machine.loaded == "scrub-anchor \"com.apple/*\"\nanchor \"com.apple/*\"\nanchor \"\(Shield.anchor)\"\nload anchor \"com.apple\" from \"/etc/pf.anchors/com.apple\"\n")
        #expect(FileManager.default.fileExists(atPath: token) && machine.isEnabled)

        #expect(shield.lower() == ShieldReport(isUp: false) && !shield.isUp)
        #expect(machine.loaded == FakeFilter.base && !FileManager.default.fileExists(atPath: token))
        #expect(!machine.isEnabled, "the filter is switched off again with the reference it was switched on with")
        // Lowering what is not up is harmless.
        #expect(shield.lower() == ShieldReport(isUp: false))
    }

    @Test func neverHalfABlock() {
        for step in ["-f -", "-E", "-s rules"] {
            let machine = FakeFilter(), shield = shield(machine)
            machine.broken = [step]
            #expect(shield.raise() == ShieldReport(isUp: false, didWork: false), "\(step)")
            machine.broken = []
            #expect(!shield.isUp && machine.loaded == FakeFilter.base, "\(step)")
        }
    }

    @Test func aBlockNobodyAsksIsNotUpAndGoesUpAgain() {
        let machine = FakeFilter(), shield = shield(machine)
        #expect(shield.raise().isUp)
        // Another program loads the main rules anew. The block keeps its rules, and nothing leads to
        // them any more.
        _ = machine.run("/sbin/pfctl", ["-f", "/etc/pf.conf"], nil)
        #expect(!shield.isUp)
        #expect(shield.raise() == ShieldReport(isUp: true) && shield.isUp)
        #expect(machine.log.filter { $0 == "pfctl -E" }.count == 1, "one reference, however often it goes up")
    }

    @Test func rulesAndReferencesAreReadStrictly() {
        #expect(Shield.rules == "pass quick on lo0 all\nblock drop quick all\n" && Shield.anchor == "ch.jexnator.forcequitter.lockdown")
    }
}

struct RadioTests {
    @Test func wifiIsFoundSwitchedAndCheckedAfterwards() {
        let machine = Switch(), radio = Radio(run: machine.run)
        #expect(radio.device == "en0" && radio.isOn == true)
        #expect(radio.set(false) && !machine.isOn && radio.isOn == false)
        #expect(radio.set(true) && machine.isOn)
        // A switch that says yes and does nothing is not believed.
        machine.isStuck = true
        #expect(!radio.set(false) && machine.isOn)

        let wired = Switch()
        wired.hasWifi = false
        #expect(Radio(run: wired.run).device == nil && Radio(run: wired.run).isOn == nil && !Radio(run: wired.run).set(false))
        // A device name is only taken if it looks like one.
        #expect(Radio.device(in: "Hardware Port: Wi-Fi\nDevice: en0; reboot\n") == nil && Radio.device(in: "Hardware Port: AirPort\nDevice: en1\n") == "en1")
    }
}

@Suite(.serialized)
struct LockdownCallTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test func theHelperCarriesOutFourThingsAndSaysHowItStands() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shield = Shield(run: FakeFilter().run, base: { FakeFilter.base }, directory: directory), radio = Radio(run: Switch().run)
        #expect(LockdownCall.report.perform(shield: shield, radio: radio) == .init(shield: ShieldReport(isUp: false), wifi: true))
        #expect(LockdownCall.block.perform(shield: shield, radio: radio).shield == ShieldReport(isUp: true))
        #expect(LockdownCall.wifi(false).perform(shield: shield, radio: radio) == .init(shield: ShieldReport(isUp: true), wifi: false))
        #expect(LockdownCall.unblock.perform(shield: shield, radio: radio) == .init(shield: ShieldReport(isUp: false), wifi: false))
        // Nothing but these four shapes can be decoded into a call.
        #expect((try? JSONDecoder().decode(LockdownCall.self, from: Data(#"{"shell":{"_0":"pfctl -d"}}"#.utf8))) == nil)
        let wire = try JSONEncoder().encode(LockdownCall.wifi(true))
        #expect(try JSONDecoder().decode(LockdownCall.self, from: wire) == .wifi(true))
    }
}
