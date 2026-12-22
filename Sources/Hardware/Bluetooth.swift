import Foundation

/// The power switch of the Bluetooth controller. macOS has no public way to flip it, so the two
/// functions it uses itself are looked up at run time. Without them the switch is simply not there.
///
/// Whichever is called first makes macOS ask the user, and returns only once they have answered.
/// The app goes through `BluetoothSwitch`, which sees to it that this never happens by surprise.
public enum Bluetooth {
    private typealias Read = @convention(c) () -> Int32
    private typealias Write = @convention(c) (Int32) -> Int32

    private static let image = "/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth"
    private static let readPower = Dynamic.function("IOBluetoothPreferenceGetControllerPowerState", in: image, as: Read.self)
    private static let writePower = Dynamic.function("IOBluetoothPreferenceSetControllerPowerState", in: image, as: Write.self)

    /// macOS ends a process on the spot if it touches Bluetooth without saying why in its
    /// Info.plist. A binary that runs outside the app bundle (a test, a command line build) has no
    /// such text, so for it the switch does not exist.
    private static let mayAsk = Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil

    public static var isAvailable: Bool { mayAsk && readPower != nil && writePower != nil }

    /// Nil if it cannot be told.
    public static var isOn: Bool? {
        guard isAvailable else { return nil }
        return readPower.map { $0() != 0 }
    }

    public static func setPower(_ isOn: Bool) {
        guard isAvailable else { return }
        _ = writePower?(isOn ? 1 : 0)
    }
}
