#if DEBUG
import BatteryCore
import ModuleKit

/// A battery on paper, for screenshots. Debug builds only.
@MainActor
public enum BatteryPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    static func world(_ reading: BatteryReading, facts: BatteryFacts = BatteryFacts(limit: 80, health: 91, condition: "Good"),
                      report: DrainReport = DrainReport(state: .draining, target: 60)) -> BatteryModel.World {
        BatteryModel.World(read: { reading }, facts: { facts }, canDrain: true,
                           connect: { _ in HelperLine(send: { _ in report }, close: {}) }, ask: { _ in report }, openSettings: {})
    }

    private static func scene(_ name: String, world: BatteryModel.World, setup: @escaping @MainActor @Sendable (BatteryModel) -> Void = { _ in }) -> Scene {
        let real = BatteryModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = BatteryModel(context: context, world: world, isLive: false)
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("battery", world: world(BatteryReading(charge: 80, isOnAdapter: true, cycles: 212, flow: 0, load: 11.4, adapterWatts: 96, temperature: 30.6))),
        scene("battery-drain", world: world(BatteryReading(charge: 74, minutesLeft: 312, cycles: 212, flow: -13.8, load: 13.8, temperature: 31.2))) { $0.drain() },
    ]
}
#endif
