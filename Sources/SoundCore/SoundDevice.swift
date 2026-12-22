import Foundation

/// Which way the sound goes through a device.
public enum Direction: String, CaseIterable, Sendable {
    case output, input
}

/// A device sound goes out of or comes in through.
public struct SoundDevice: Identifiable, Equatable, Sendable {
    /// What kind of thing it is, by the way it is attached.
    public enum Kind: String, Sendable {
        case builtIn, usb, bluetooth, display, airPlay, phone, virtual, other
    }

    /// The number Core Audio gives it until it is unplugged.
    public let id: UInt32
    /// The name Core Audio knows it by for good, on whatever port and after every restart.
    public let uid: String
    public var name: String
    public var kind: Kind
    /// Between 0 and 1. Nil if the device has no volume macOS can set, as displays do.
    public var volume: Double?
    /// Nil if the device cannot be muted.
    public var isMuted: Bool?
    /// The device sound goes to, or comes from, unless an app picks another.
    public var isDefault: Bool
    /// It runs right now, for whatever reason: one that plays and listens does so for either.
    public var isInUse: Bool

    public init(id: UInt32, uid: String? = nil, name: String, kind: Kind = .other, volume: Double? = nil, isMuted: Bool? = nil, isDefault: Bool = false, isInUse: Bool = false) {
        self.id = id
        self.uid = uid ?? String(id)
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

    /// Whether macOS can silence it at all. It cannot with the microphone of an iPhone, and with
    /// most displays.
    public var canBeSilenced: Bool {
        isMuted != nil || volume != nil
    }

    public func symbol(_ direction: Direction) -> String {
        switch (kind, direction) {
        case (.display, _): "display"
        case (.airPlay, _): "airplayaudio"
        case (.phone, _): "iphone"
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
        case .phone: "iPhone or iPad"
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

/// A program that plays or takes sound in right now.
public struct Program: Equatable, Sendable {
    public let pid: Int32
    /// The devices it plays through, by number. Nil if it does not play.
    public let playing: [UInt32]?
    /// The devices it listens through. Nil if it does not listen.
    public let listening: [UInt32]?

    public init(pid: Int32, playing: [UInt32]? = nil, listening: [UInt32]? = nil) {
        self.pid = pid
        self.playing = playing
        self.listening = listening
    }
}

/// What somebody wants to be told about.
public enum Attention: Sendable {
    /// Every device, camera and program.
    case everything
    /// Only microphones: that one comes, goes, or is set to something else.
    case microphones
}

/// The sound devices and cameras of this Mac. A seam, so that everything above it can be tested
/// without touching a real device.
public protocol SoundSystem: Sendable {
    func devices(_ direction: Direction) -> [SoundDevice]
    func cameras() -> [Camera]
    /// The programs that play or take sound in right now, as Core Audio itself counts them. A
    /// device only says that it runs, which for one that plays and listens says neither which
    /// of the two it is nor for whom. Nil if this macOS keeps no such list.
    func programs() -> [Program]?
    /// Makes a device the one sound goes to, or comes from.
    @discardableResult func choose(_ device: UInt32, for direction: Direction) -> Bool
    @discardableResult func setVolume(_ volume: Double, of device: UInt32, _ direction: Direction) -> Bool
    @discardableResult func setMuted(_ isMuted: Bool, of device: UInt32, _ direction: Direction) -> Bool
    /// Calls back whenever something changes: a device is plugged in, the volume is turned, an app
    /// starts to listen. Nothing is polled. Returns the way to stop.
    func watch(_ what: Attention, _ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void
}
