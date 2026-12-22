#if DEBUG
import CoreGraphics
import DisplaysCore
import Hardware
import ModuleKit

/// Prepared states of the module for screenshots. Debug builds only.
@MainActor
public enum DisplaysPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest

        init(_ name: String, _ fixture: DisplaysModel.Fixture) {
            self.name = name
            let real = DisplaysModule.manifest
            manifest = ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) {
                DisplaysModel(context: $0, fixture: fixture)
            }
        }
    }

    private static let builtin = Monitor(screen: Screen(id: 1, identity: .init(vendor: 0x0610, model: 0xA050, serial: 0), isBuiltin: true,
                                                        width: 3024, height: 1964, isNative: true), reach: .native, readings: [.brightness: .backlight(0.62)])
    private static func wide(brightness: Int = 70) -> Monitor {
        Monitor(screen: Screen(id: 2, identity: .init(vendor: 0x10AC, model: 0xA0E8, serial: 1), isMain: true, width: 3440, height: 1440),
                reach: .channel,
                readings: [.brightness: Reading(current: brightness, maximum: 100), .contrast: Reading(current: 75, maximum: 100),
                           .volume: Reading(current: 30, maximum: 100)])
    }
    private static let old = Monitor(screen: Screen(id: 3, identity: .init(vendor: 0x0472, model: 0x1916, serial: 0), width: 1280, height: 1024),
                                     reach: .shade)
    private static let names: [CGDirectDisplayID: String] = [1: "Built-in Liquid Retina XDR Display", 2: "Meridian 34 Ultrawide", 3: "Office LCD 19"]

    /// A backlight that answers and never moves.
    private static let still = Backlight(level: { _ in 0.62 }, set: { _, _ in false }, tells: true)

    public static let scenes: [Scene] = [
        Scene("displays", .init(monitors: [wide(), builtin], names: names, usesKeys: true, movesTogether: true, backlight: still)),
        Scene("displays-mixed", .init(monitors: [wide(brightness: 0), old, builtin], names: names, shades: [2: 0.45, 3: 0.3], usesKeys: true, backlight: still)),
        Scene("displays-builtin", .init(monitors: [builtin], names: names)),
        Scene("displays-permission", .init(monitors: [wide(), builtin], names: names, usesKeys: true, keysAllowed: false)),
    ]
}
#endif
