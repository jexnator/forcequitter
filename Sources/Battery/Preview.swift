#if DEBUG
import BatteryCore
import Foundation
import ModuleKit
import ProcessesCore

/// A battery on paper, for screenshots. Debug builds only.
@MainActor
public enum BatteryPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    static func world(_ reading: BatteryReading, facts: BatteryFacts = BatteryFacts(limit: 80, health: 91, condition: "Good"), hardest: Worker? = nil, isSaving: Bool = false,
                      report: DrainReport = DrainReport(state: .draining, target: 60)) -> BatteryModel.World {
        BatteryModel.World(read: { reading }, facts: { facts }, hardest: { _ in hardest }, canDrain: true, canSave: { true }, isSaving: { isSaving }, energyProfile: { [:] }, setEnergy: { _ in true },
                           connect: { _ in HelperLine(send: { _ in report }, close: {}) }, ask: { _ in report }, attend: { _ in {} },
                           // A quarter to three, wherever the picture is taken.
                           now: { Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 14, minute: 45)) ?? .now }, openSettings: {})
    }

    private static func scene(_ name: String, world: BatteryModel.World, setup: @escaping @MainActor @Sendable (BatteryModel) -> Void = { _ in }) -> Scene {
        let real = BatteryModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = BatteryModel(context: context, world: world, isLive: false)
            setup(model)
            return model
        })
    }

    private static let safari = Worker(path: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app", name: "Safari", cores: 1.4)

    public static let scenes: [Scene] = [
        scene("battery", world: world(BatteryReading(charge: 64, minutesLeft: 312, cycles: 212, ratedCycles: 1000, flow: -11.4, load: 11.4, temperature: 30.6, capacity: 72),
                                      hardest: safari)),
        scene("battery-held", world: world(BatteryReading(charge: 80, isOnAdapter: true, cycles: 212, ratedCycles: 1000, flow: 0, load: 18.2, supply: 18.2, adapterWatts: 96,
                                                          temperature: 30.6, capacity: 72), hardest: safari)),
        scene("battery-charging", world: world(BatteryReading(charge: 38, isCharging: true, isOnAdapter: true, minutesLeft: 52, cycles: 212, ratedCycles: 1000, flow: 43, load: 18.2,
                                                              supply: 61.2, adapterWatts: 96, temperature: 33.8, capacity: 72))),
        scene("battery-weak", world: world(BatteryReading(charge: 52, isOnAdapter: true, cycles: 212, ratedCycles: 1000, flow: -14.6, load: 43, supply: 28.4, adapterWatts: 30,
                                                          temperature: 34.1, capacity: 72), facts: BatteryFacts(health: 91, condition: "Good"),
                                           hardest: Worker(path: "/Applications/Lanternfish.app", name: "Lanternfish", cores: 7.2), isSaving: true)),
        scene("battery-drain", world: world(BatteryReading(charge: 74, minutesLeft: 312, cycles: 212, ratedCycles: 1000, flow: -13.8, load: 13.8, temperature: 31.2, capacity: 72),
                                            hardest: safari)) { $0.drain() },
        scene("battery-low", world: world(BatteryReading(charge: 7, cycles: 212, flow: -9.2, load: 9.2), facts: BatteryFacts())),
    ]
}
#endif
