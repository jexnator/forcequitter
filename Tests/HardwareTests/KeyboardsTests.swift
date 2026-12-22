import Testing
@testable import Hardware

struct KeyboardsTests {
    private let builtIn = Keyboards.Keyboard(transport: "SPI", isBuiltIn: true)
    private let wireless = Keyboards.Keyboard(transport: "Bluetooth", isBuiltIn: false)
    private let wired = Keyboards.Keyboard(transport: "USB", isBuiltIn: false)

    @Test func bluetoothIsNeededWhereItCarriesTheOnlyKeyboardThatIsCertain() {
        #expect(Keyboards.needBluetooth([wireless]) && Keyboards.needBluetooth([Keyboards.Keyboard(transport: "BluetoothLowEnergy", isBuiltIn: false)]))
        // Security keys and headsets pass themselves off as keyboards on a cable.
        #expect(Keyboards.needBluetooth([wired, wireless]))
        #expect(!Keyboards.needBluetooth([builtIn, wireless]) && !Keyboards.needBluetooth([wired]) && !Keyboards.needBluetooth([]))
    }

    @Test func theKeyboardsOfThisMacAreReadWithoutAnyPermission() {
        #expect(Keyboards.connected().filter(\.isBuiltIn).count <= 1)
    }
}
