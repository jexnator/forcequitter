import Foundation

/// Which way the sound goes through a device.
public enum Direction: String, CaseIterable, Sendable {
    case output, input
}

/// A device sound goes out of or comes in through.
public struct SoundDevice: Identifiable, Equatable, Sendable {
    /// What kind of thing it is, by the way it is attached.
    public enum Kind: String, Sendable {
        case builtIn, usb, bluetooth, display, airPlay, virtual, other
    }

    public let id: UInt32
    public var name: String
    public var kind: Kind
    /// Between 0 and 1. Nil if the device has no volume macOS can set, as displays do.
    public var volume: Double?
    /// Nil if the device cannot be muted.
    public var isMuted: Bool?
    /// The device sound goes to, or comes from, unless an app picks another.
    public var isDefault: Bool
    /// Some app is playing through it or listening to it right now.
    public var isInUse: Bool

    public init(id: UInt32, name: String, kind: Kind = .other, volume: Double? = nil, isMuted: Bool? = nil, isDefault: Bool = false, isInUse: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.volume = volume
        self.isMuted = isMuted
        self.isDefault = isDefault
        self.isInUse = isInUse
    }

    /// Silent: muted, or turned all the way down where it has no mute.
    public var isSilent: Bool {
        isMuted ?? (volume == 0)
    }

    public func symbol(_ direction: Direction) -> String {
        switch (kind, direction) {
        case (.display, _): "display"
        case (.airPlay, _): "airplayaudio"
        case (.virtual, _): "waveform"
        case (.bluetooth, .output): "headphones"
        case (.builtIn, .output): "laptopcomputer"
        case (_, .output): "hifispeaker"
        case (_, .input): "mic"
        }
    }

    /// The way it is attached, in a word or two.
    public var kindTitle: String {
        switch kind {
        case .builtIn: "Built in"
        case .usb: "USB"
        case .bluetooth: "Bluetooth"
        case .display: "Display"
        case .airPlay: "AirPlay"
        case .virtual: "Virtual"
        case .other: "External"
        }
    }
}

/// A camera, and whether some app has it on.
public struct Camera: Identifiable, Equatable, Sendable {
    public let id: UInt32
    public var name: String
    public var isInUse: Bool

    public init(id: UInt32, name: String, isInUse: Bool = false) {
        self.id = id
        self.name = name
        self.isInUse = isInUse
    }
}

/// A program that takes sound in right now.
public struct Listener: Equatable, Sendable {
    public let pid: Int32
    /// The name macOS knows its app under; empty for a program that is no app.
    public let bundle: String

    public init(pid: Int32, bundle: String = "") {
        self.pid = pid
        self.bundle = bundle
    }
}

/// The sound devices and cameras of this Mac. A seam, so that everything above it can be tested
/// without touching a real device.
public protocol SoundSystem: Sendable {
    func devices(_ direction: Direction) -> [SoundDevice]
    func cameras() -> [Camera]
    /// The programs that take sound in right now, as Core Audio itself counts them. A device
    /// only says that it runs, which for one that plays and listens says nothing about listening.
    func listeners() -> [Listener]
    /// Makes a device the one sound goes to, or comes from.
    @discardableResult func choose(_ device: UInt32, for direction: Direction) -> Bool
    @discardableResult func setVolume(_ volume: Double, of device: UInt32, _ direction: Direction) -> Bool
    @discardableResult func setMuted(_ isMuted: Bool, of device: UInt32, _ direction: Direction) -> Bool
    /// Calls back whenever anything about the devices or cameras changes: one is plugged in, the
    /// volume is turned, an app starts to listen. Nothing is polled. Returns the way to stop.
    func watch(_ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void
}
