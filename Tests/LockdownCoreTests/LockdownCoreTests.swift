import ForcequitterKit
import Foundation
import Testing
@testable import LockdownCore

/// A packet filter and a Wi-Fi switch that exist only here, with a record of every command.
private final class Machine: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [String] = []
    private var anchorRules = ""
    private var mainRules = "anchor \"com.apple/*\"\n"
    private var isEnabled = false
    private var wifi = true
    /// Commands that fail, by a word they contain.
    var broken: Set<String> = []
    var hasWifi = true

    var log: [String] { lock.withLock { commands } }
    var isWifiOn: Bool { lock.withLock { wifi } }
    var loaded: String { lock.withLock { mainRules } }

    var run: Shield.Runner {
        { tool, arguments, input in
            self.lock.withLock {
                let line = ([URL(fileURLWithPath: tool).lastPathComponent] + arguments).joined(separator: " ")
                self.commands.append(line)
                if self.broken.contains(where: { line.contains($0) }) { return (1, "pfctl: Syntax error") }
                switch arguments {
                case ["-a", Shield.anchor, "-f", "-"]: self.anchorRules = input ?? ""
                case ["-f", "-"]: self.mainRules = input ?? ""
                case ["-f", "/etc/pf.conf"]: self.mainRules = "anchor \"com.apple/*\"\n"
                case ["-E"]:
                    self.isEnabled = true
                    return (0, "No ALTQ support in kernel\npf enabled\nToken : 15240948207134412345\n")
                case ["-X", "15240948207134412345"]: self.isEnabled = false
                case ["-a", Shield.anchor, "-F", "all"]: self.anchorRules = ""
                case ["-a", Shield.anchor, "-s", "rules"]: return (0, self.anchorRules.isEmpty ? "" : "pass quick on lo0 all flags S/SA keep state\nblock drop quick all\n")
                case ["-s", "info"]: return (0, "Status: \(self.isEnabled ? "Enabled" : "Disabled") for 0 days 00:01:00\n")
                case ["-listallhardwareports"]:
                    return (0, self.hasWifi ? "\nHardware Port: Ethernet\nDevice: en5\n\nHardware Port: Wi-Fi\nDevice: en0\nEthernet Address: 00:00:00:00:00:00\n" : "\nHardware Port: Ethernet\nDevice: en5\n")
                case ["-getairportpower", "en0"]: return (0, "Wi-Fi Power (en0): \(self.wifi ? "On" : "Off")\n")
                case ["-setairportpower", "en0", "off"]: self.wifi = false
                case ["-setairportpower", "en0", "on"]: self.wifi = true
                default: return (1, "unexpected: \(line)")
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

    private func shield(_ machine: Machine) -> Shield {
        Shield(run: machine.run, base: { "scrub-anchor \"com.apple/*\"\nanchor \"com.apple/*\"\nload anchor \"com.apple\" from \"/etc/pf.anchors/com.apple\"\n" }, directory: directory)
    }

    private var token: String { directory.appending(path: "\(Identity.helper).pf-token").path }

    @Test func theBlockGoesUpInOrderIsCheckedAndComesDownTheSameWay() {
        let machine = Machine(), shield = shield(machine)
        #expect(!shield.isUp)
        #expect(shield.raise() == ShieldReport(isUp: true) && shield.isUp)
        #expect(Array(machine.log.dropFirst(2).prefix(3)) == ["pfctl -a \(Shield.anchor) -f -", "pfctl -f -", "pfctl -E"])
        // Hooked in after the system's own filter rules, before anything is loaded.
        #expect(machine.loaded == "scrub-anchor \"com.apple/*\"\nanchor \"com.apple/*\"\nanchor \"\(Shield.anchor)\"\nload anchor \"com.apple\" from \"/etc/pf.anchors/com.apple\"\n\n")
        #expect(FileManager.default.fileExists(atPath: token))

        #expect(shield.lower() == ShieldReport(isUp: false) && !shield.isUp)
        #expect(machine.loaded == "anchor \"com.apple/*\"\n" && !FileManager.default.fileExists(atPath: token))
        #expect(machine.log.contains("pfctl -X 15240948207134412345"), "the filter is switched off again with the reference it was switched on with")
        // Lowering what is not up is harmless.
        #expect(shield.lower() == ShieldReport(isUp: false))
    }

    @Test func neverHalfABlock() {
        for step in ["-f -", "-E", "-s rules"] {
            let machine = Machine(), shield = shield(machine)
            machine.broken = [step]
            #expect(shield.raise() == ShieldReport(isUp: false, didWork: false), "\(step)")
            machine.broken = []
            #expect(!shield.isUp && machine.loaded == "anchor \"com.apple/*\"\n", "\(step)")
        }
    }

    @Test func rulesAndReferencesAreReadStrictly() {
        #expect(Shield.rules == "pass quick on lo0 all\nblock drop quick all\n" && Shield.anchor == "ch.jexnator.forcequitter.lockdown")
        // Hooking in twice leaves one hook; a rule file without any anchor gets it at the end.
        let once = Shield.hooked("anchor \"com.apple/*\"\n")
        #expect(Shield.hooked(once).components(separatedBy: Shield.anchor).count == 2)
        #expect(Shield.hooked("").trimmingCharacters(in: .whitespacesAndNewlines) == "anchor \"\(Shield.anchor)\"")
        #expect(Shield.token(in: "pf enabled\nToken : 123456\n") == "123456")
        #expect(Shield.token(in: "pf enabled\n") == nil && Shield.token(in: "Token : 12; rm -rf /\n") == nil && Shield.token(in: "Token : \n") == nil)
    }
}

struct RadioTests {
    @Test func wifiIsFoundSwitchedAndCheckedAfterwards() {
        let machine = Machine(), radio = Radio(run: machine.run)
        #expect(radio.device == "en0" && radio.isOn == true)
        #expect(radio.set(false) && !machine.isWifiOn && radio.isOn == false)
        #expect(radio.set(true) && machine.isWifiOn)
        // A switch that says yes and does nothing is not believed.
        machine.broken = ["-setairportpower"]
        #expect(!radio.set(false) && machine.isWifiOn)

        let wired = Machine()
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
        let machine = Machine(), shield = Shield(run: machine.run, base: { "anchor \"com.apple/*\"\n" }, directory: directory), radio = Radio(run: machine.run)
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
