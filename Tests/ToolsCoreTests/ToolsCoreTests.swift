import ForcequitterKit
import Foundation
import Testing
import XPC
@testable import ToolsCore

@Suite struct PowerTests {
    @Test func theSwitchesAreReadPerPowerSource() {
        let output = """
            Battery Power:
             Sleep On Power Button 1
             lowpowermode         0
             standby              1
             ttyskeepawake        1
             hibernatemode        3
             powernap             0
             hibernatefile        /var/vm/sleepimage
             displaysleep         2
             womp                 0
             networkoversleep     0
             sleep                1
             tcpkeepalive         1
             disksleep            10
            AC Power:
             Sleep On Power Button 1
             powernap             1
             womp                 1
             sleep                0 (sleep prevented by powerd)
             tcpkeepalive         1
            """
        #expect(PowerSettings.parse(output) == [.battery: [.powernap: false, .womp: false, .tcpkeepalive: true],
                                                .charger: [.powernap: true, .womp: true, .tcpkeepalive: true]])
        // A desktop Mac has no battery section, and a switch a Mac does not have is simply absent.
        #expect(PowerSettings.parse("AC Power:\n powernap 1\n sleep 10\n") == [.charger: [.powernap: true]])
        #expect(PowerSettings.parse("").isEmpty && PowerSettings.parse("powernap 1").isEmpty)
    }

    @Test func thisMacSaysWhatItsSwitchesAre() {
        let profile = PowerSettings.current()
        // Every Mac runs on something, and every one of them knows Power Nap or network wake.
        #expect(!profile.isEmpty)
        #expect(profile.values.allSatisfy { !$0.isEmpty })
    }

    @Test func onlyTheNamedSwitchesCanReachPmset() throws {
        let call = ToolsCall.power(source: .battery, switches: [.womp: false, .powernap: true])
        #expect(call.arguments == ["-b", "powernap", "1", "womp", "0"])
        #expect(ToolsCall.power(source: .charger, switches: [.tcpkeepalive: false]).arguments == ["-c", "tcpkeepalive", "0"])
        #expect(ToolsCall.namespace == "tools")

        // What the helper decodes is all it will ever act on: another key or another value is no call at all.
        var router = Router()
        router.serve(ToolsCall.self) { _ in true }
        func answer(_ json: String) -> Failure? {
            let message = xpc_dictionary_create_empty(), reply = xpc_dictionary_create_empty()
            xpc_dictionary_set_int64(message, "version", Wire.version)
            xpc_dictionary_set_string(message, "namespace", ToolsCall.namespace)
            Data(json.utf8).withUnsafeBytes { xpc_dictionary_set_data(message, "body", $0.baseAddress!, $0.count) }
            return Wire.answer(message, into: reply, using: router)
        }
        let honest = String(decoding: try JSONEncoder().encode(call), as: UTF8.self)
        #expect(answer(honest) == nil)
        #expect(answer(honest.replacingOccurrences(of: "womp", with: "hibernatemode")) == .malformed)
        #expect(answer(honest.replacingOccurrences(of: "battery", with: "-a disablesleep 1")) == .malformed)
        #expect(answer(honest.replacingOccurrences(of: "false", with: #""0; rm -rf /""#)) == .malformed)
        #expect(answer(#"{"shell":{"command":"id"}}"#) == .malformed)
        // Nothing to switch is nothing to run.
        #expect(ToolsCall.power(source: .battery, switches: [:]).perform())
    }

    @Test func whatTheMacItselfIsStaysAndTheRestCanGo() {
        // The startup disk: internal, not ejectable, local.
        #expect(!Volume.isRemovable(internal: true, ejectable: false, removable: false, local: true))
        // A USB disk, a card, a disk image, a network share.
        #expect(Volume.isRemovable(internal: false, ejectable: true, removable: true, local: true))
        #expect(Volume.isRemovable(internal: true, ejectable: true, removable: false, local: true))
        #expect(Volume.isRemovable(internal: nil, ejectable: nil, removable: nil, local: false))
        // What macOS cannot say anything about is left alone.
        #expect(!Volume.isRemovable(internal: nil, ejectable: nil, removable: nil, local: nil))
        // On this Mac the startup disk is never on the list.
        #expect(!Volume.removable().contains { $0.url.path == "/" })
    }
}
