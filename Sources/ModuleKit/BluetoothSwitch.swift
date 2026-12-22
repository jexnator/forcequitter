import CoreBluetooth
import Hardware

/// The power switch of Bluetooth, the way a module may touch it.
///
/// macOS guards Bluetooth with a question of its own, and whoever touches it first waits until
/// somebody has answered. So nothing here touches it before the user has said yes, and the
/// question only comes up when a module has it asked: while the user is there to answer.
public struct BluetoothSwitch {
    /// What stands between a module and the switch.
    public enum Hurdle: Sendable {
        /// This Mac lets no app flip it.
        case missing
        /// macOS has not asked the user yet.
        case unasked
        /// The user has said no.
        case refused

        public var text: String {
            switch self {
            case .missing: "macOS keeps Bluetooth to itself here"
            case .unasked: "macOS asks for your yes first"
            case .refused: "Not allowed under Privacy & Security"
            }
        }
    }

    /// Nil if nothing does. Looking never makes macOS ask.
    public var hurdle: @MainActor () -> Hurdle?
    /// Has macOS ask if it has not yet, and returns once the user has answered.
    public var ask: @MainActor () async -> Void
    /// Nil if it cannot be told.
    public var isOn: @MainActor () -> Bool?
    public var set: @MainActor (Bool) -> Void

    public init(hurdle: @escaping @MainActor () -> Hurdle? = { nil }, ask: @escaping @MainActor () async -> Void = {},
                isOn: @escaping @MainActor () -> Bool? = { true }, set: @escaping @MainActor (Bool) -> Void = { _ in }) {
        self.hurdle = hurdle
        self.ask = ask
        self.isOn = isOn
        self.set = set
    }

    public static var system: Self {
        Self(hurdle: { standing }, ask: { await question() }, isOn: { standing == nil ? Bluetooth.isOn : nil }, set: { if standing == nil { Bluetooth.setPower($0) } })
    }

    /// How it stands, in a word or two.
    @MainActor public var summary: String {
        hurdle().map { "out of reach: \($0.text)" } ?? isOn().map { $0 ? "on" : "off" } ?? "unknown"
    }

    /// What there is to say once the answer was no: only the user can change it.
    @MainActor public static var refusal: Headline {
        Headline(title: "macOS keeps Bluetooth from Forcequitter.", detail: "Your answer stands under Privacy & Security.", isAlert: true,
                 offer: .init("Open that setting") { SystemSettings.open("com.apple.preference.security?Privacy_Bluetooth") })
    }

    // MARK: The system

    @MainActor private static var asking: Task<Void, Never>?

    @MainActor private static var standing: Hurdle? {
        guard Bluetooth.isAvailable else { return .missing }
        return switch CBManager.authorization {
        case .allowedAlways: nil
        case .notDetermined: .unasked
        default: .refused
        }
    }

    /// The first touch brings the question up and returns with the answer. Whoever asks again in
    /// the meantime waits for the same one.
    @MainActor private static func question() async {
        guard standing == .unasked else { return }
        let task = asking ?? Task { _ = await background { Bluetooth.isOn } }
        asking = task
        await task.value
        asking = nil
    }
}
