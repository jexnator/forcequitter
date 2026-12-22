import CoreGraphics
import Hardware

/// The way to the backlight of a display that macOS looks after itself.
public struct Backlight: Sendable {
    /// Where it stands between 0 and 1; nil if that cannot be read.
    public var level: @Sendable (CGDirectDisplayID) -> Double?
    /// Moves it; false if macOS did not take it.
    public var set: @Sendable (CGDirectDisplayID, Double) -> Bool
    /// Calls back whenever it moves, whoever moved it: a key, Control Center, the light in the
    /// room. Returns the way to stop, or nil if macOS does not tell.
    public var watch: Watch
    /// Whether macOS tells at all.
    public var tells: Bool

    public typealias Watch = @Sendable (CGDirectDisplayID, @escaping @Sendable (Double) -> Void) -> (@Sendable () -> Void)?

    public init(level: @escaping @Sendable (CGDirectDisplayID) -> Double?, set: @escaping @Sendable (CGDirectDisplayID, Double) -> Bool,
                tells: Bool = false, watch: @escaping Watch = { _, _ in nil }) {
        self.level = level
        self.set = set
        self.watch = watch
        self.tells = tells
    }

    /// The real one.
    public static let system = Backlight(level: { NativeBrightness.level(of: $0) }, set: { NativeBrightness.set($1, of: $0) },
                                         tells: NativeBrightness.canWatch, watch: { NativeBrightness.watch($0, $1) })
    /// No way at all: the display is left to macOS.
    public static let none = Backlight(level: { _ in nil }, set: { _, _ in false })
}
