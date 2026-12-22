import DisplaysCore
import Hardware

/// The way to the volume of a display the sound goes to: macOS cannot set it, the control channel
/// of the display can. A seam, like `SoundSystem`.
public struct DisplaySound: Sendable {
    /// Where the volume of a display stands, in its own units.
    public struct Volume: Equatable, Sendable {
        public let display: UInt32
        public var reading: Reading

        public init(display: UInt32, reading: Reading) {
            self.display = display
            self.reading = reading
        }
    }

    /// Asks the display behind a sound device, known by the name of that device. Takes it a
    /// moment. Nil if none answers.
    public var ask: @Sendable (_ device: String) async -> Volume?
    public var set: @Sendable (Volume) -> Void

    public init(ask: @escaping @Sendable (String) async -> Volume?, set: @escaping @Sendable (Volume) -> Void) {
        self.ask = ask
        self.set = set
    }

    public static let system: DisplaySound = {
        let monitors = Monitors()
        return DisplaySound(ask: { device in
            let display = KeyRouting.volumeTarget(for: device, in: await monitors.survey([.volume]))
            return display.flatMap { display in display.readings[.volume].map { Volume(display: display.id, reading: $0) } }
        }, set: { volume in
            monitors.set(.volume, of: volume.display, to: volume.reading.current)
        })
    }()

    /// No display answers.
    public static let none = DisplaySound(ask: { _ in nil }, set: { _ in })
}
