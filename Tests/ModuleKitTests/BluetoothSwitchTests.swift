import Testing
@testable import ModuleKit

@MainActor
@Suite struct BluetoothSwitchTests {
    /// macOS ends a process on the spot that touches Bluetooth without saying why, and a test
    /// says nothing of the kind: that this one is still here is the proof.
    @Test func nothingTouchesBluetoothWhereTheProgramDoesNotSayWhy() async {
        let bluetooth = BluetoothSwitch.system
        await bluetooth.ask()
        bluetooth.set(true)
        #expect(bluetooth.hurdle() == .missing && bluetooth.isOn() == nil)
        #expect(bluetooth.summary == "out of reach: macOS keeps Bluetooth to itself here")
    }

    @Test func theSummarySaysHowItStands() {
        #expect(BluetoothSwitch().summary == "on" && BluetoothSwitch(isOn: { false }).summary == "off" && BluetoothSwitch(isOn: { nil }).summary == "unknown")
        #expect(BluetoothSwitch(hurdle: { .refused }).summary == "out of reach: Not allowed under Privacy & Security")
    }
}
