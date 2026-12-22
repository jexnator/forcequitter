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

    @Test func quietIsWhereNothingIsOnAndBackIsTheWayAMacComes() {
        let usual: PowerProfile = [.battery: [.powernap: false, .womp: false, .tcpkeepalive: true], .charger: [.powernap: true, .womp: true]]
        #expect(!usual.isQuiet && usual.silenced.isQuiet)
        // The same switches, and none this Mac does not have.
        #expect(usual.silenced == [.battery: [.powernap: false, .womp: false, .tcpkeepalive: false], .charger: [.powernap: false, .womp: false]])
        #expect(usual.silenced.factory == [.battery: [.powernap: true, .womp: false, .tcpkeepalive: true], .charger: [.powernap: true, .womp: true]])
        #expect(usual.silenced.joined(usual) == usual && usual.joined(usual.silenced) == usual)
        // A Mac that says nothing is not called quiet.
        #expect(!PowerProfile().isQuiet)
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
        // On this Mac the startup disk is never on the list, nor the one with the user's folder.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(!Volume.removable().contains { $0.url.path == "/" || home.hasPrefix($0.url.path + "/") })
    }

    @Test func severalVolumesGoAtTheSameTime() async {
        /// Lets nobody through before everybody is there.
        actor Gate {
            private var waiting: [CheckedContinuation<Void, Never>] = []
            private(set) var names: [String] = []

            func pass(_ name: String, of count: Int) async {
                names.append(name)
                guard names.count < count else { return waiting.forEach { $0.resume() } }
                await withCheckedContinuation { waiting.append($0) }
            }
        }
        let gate = Gate(), volumes = ["Backup", "Field Drive", "Team Share"].map { Volume(url: URL(fileURLWithPath: "/Volumes/\($0)"), name: $0) }
        // One after the other, this would never come back.
        await Volume.eject(volumes) { volume in
            await gate.pass(volume.name, of: 3)
            return volume.name != "Backup"
        }
        #expect(await gate.names.sorted() == volumes.map(\.name))
    }

    @Test func theKernelNamesWhoHoldsAVolume() {
        // The volume the tests run from is held by the tests themselves.
        let volume = Volume(url: URL(fileURLWithPath: "/System/Volumes/Data"), name: "Data")
        #expect(volume.users().contains(getpid()))
        #expect(Volume(url: URL(fileURLWithPath: "/Volumes/\(UUID().uuidString)"), name: "Gone").users().isEmpty)
    }
}

@MainActor
@Suite struct EndingTests {
    /// Starts a process that ends by itself or waits to be ended.
    private func sleeper(_ seconds: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = [seconds]
        try process.run()
        return process
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theKernelTellsWhenAProcessEnds() async throws {
        let process = try sleeper("30")
        var ends = 0
        let ending = Ending(of: process.processIdentifier) { ends += 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(ends == 0)
        process.terminate()
        await settle { ends > 0 }
        #expect(ends == 1)
        ending.cancel()

        // One that was gone before anybody asked is told of as well, or somebody would wait for ever.
        process.waitUntilExit()
        let late = Ending(of: process.processIdentifier) { ends += 1 }
        await settle { ends > 1 }
        #expect(ends == 2)
        late.cancel()
    }

    @Test func nobodyIsToldAfterLettingGo() async throws {
        let process = try sleeper("30")
        var ends = 0
        let ending = Ending(of: process.processIdentifier) { ends += 1 }
        ending.cancel()
        process.terminate()
        process.waitUntilExit()
        try await Task.sleep(for: .milliseconds(50))
        #expect(ends == 0)
    }
}

struct EnergyTests {
    private let current = Energy(capabilities: "Capabilities for AC Power:\n displaysleep\n powermode\n lowpowermode\n womp\n")
    private let older = Energy(capabilities: " lowpowermode\n highpowermode\n")
    private let plain = Energy(capabilities: "Capabilities for AC Power:\n displaysleep\n lowpowermode\n")
    private let desktop = Energy(capabilities: " displaysleep\n womp\n")

    @Test func aMacOnlyHasTheModesItLists() {
        #expect(current.hasHigh && current.hasLow && older.hasHigh && older.hasLow)
        #expect(!plain.hasHigh && plain.hasLow && !desktop.hasHigh && !desktop.hasLow)
        // A word that only contains the name is not the switch.
        #expect(!Energy(capabilities: " nopowermode\n powermodes\n").hasHigh)
    }

    @Test func everyModeBecomesTheArgumentsThisMacUnderstands() {
        #expect(current.arguments(for: .high, on: .charger) == ["-c", "powermode", "2"])
        #expect(current.arguments(for: .low, on: .battery) == ["-b", "powermode", "1"])
        #expect(current.arguments(for: .automatic, on: .battery) == ["-b", "powermode", "0"])
        #expect(older.arguments(for: .high, on: .charger) == ["-c", "lowpowermode", "0", "highpowermode", "1"])
        #expect(older.arguments(for: .automatic, on: .charger) == ["-c", "lowpowermode", "0", "highpowermode", "0"])
        #expect(plain.arguments(for: .low, on: .battery) == ["-b", "lowpowermode", "1"])
        #expect(plain.arguments(for: .automatic, on: .charger) == ["-c", "lowpowermode", "0"])
        // A mode the Mac does not have is refused, not approximated.
        #expect(plain.arguments(for: .high, on: .charger) == nil)
        for mode in EnergyMode.allCases { #expect(desktop.arguments(for: mode, on: .charger) == nil) }
    }

    @Test func everyPowerSourceHasAModeOfItsOwn() {
        #expect(Energy.profile(in: """
            Battery Power:
             standby              1
             lowpowermode         1
            AC Power:
             lowpowermode         0
             sleep                0 (sleep prevented by powerd)
            """) == [.battery: .low, .charger: .automatic])
        #expect(Energy.profile(in: "Battery Power:\n powermode 1\n lowpowermode 0\nAC Power:\n powermode 2\n") == [.battery: .low, .charger: .high])
        #expect(Energy.profile(in: "AC Power:\n lowpowermode 0\n highpowermode 1\n") == [.charger: .high])
        // A Mac without any of the modes has nothing to say about them.
        #expect(Energy.profile(in: "AC Power:\n displaysleep 10\n").isEmpty && Energy.profile(in: "").isEmpty)
    }

    @Test func thisMacAnswersAndTheHelperRefusesWhatItDoesNotHave() {
        let energy = Energy.probe(), profile = Energy.current()
        #expect(profile.isEmpty == !energy.hasLow)
        #expect(EnergyCall.namespace == "energy")
        // Refused before any tool runs, also for the source that could be set; a Mac that has the
        // mode is not tested here, since that would change its settings.
        if !energy.hasHigh { #expect(!EnergyCall.set([.battery: .automatic, .charger: .high]).perform()) }
        // Nothing to set is nothing to run.
        #expect(EnergyCall.set([:]).perform())
    }
}
