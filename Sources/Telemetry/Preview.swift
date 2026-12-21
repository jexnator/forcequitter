#if DEBUG
import Foundation
import Hardware
import ModuleKit
import TelemetryCore

/// Readings that never change, for screenshots. Debug builds only.
@MainActor
public enum TelemetryPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    static let calm: Snapshot = {
        var snapshot = Snapshot()
        snapshot.cores = [0.35, 0.28, 0.3, 0.22, 0.5, 0.14, 0.1, 0.08, 0.06, 0.04]
        snapshot.isEfficiency = [true, true] + [Bool](repeating: false, count: 8)
        snapshot.memoryUsed = 19_756_849_561
        snapshot.memoryTotal = 34_359_738_368
        snapshot.graphics = 0.07
        snapshot.temperatures = Temperatures(processor: 68, graphics: 51, battery: 29, storage: 33)
        snapshot.fans = [Fan(speed: 0, minimum: 1200, maximum: 5779), Fan(speed: 0, minimum: 1200, maximum: 6241)]
        snapshot.received = 1_258_291
        snapshot.sent = 86_016
        return snapshot
    }()

    static let ports = [
        ListeningPort(port: 3000, pid: 4821, path: "/opt/homebrew/bin/node", isLocal: true),
        ListeningPort(port: 5432, pid: 911, path: "/opt/homebrew/bin/postgres", isLocal: true),
        ListeningPort(port: 8080, pid: 5302, path: "/usr/bin/python3", isLocal: false),
    ]

    private static func scene(_ name: String, shown: Set<TelemetryModel.Reading> = [], setup: @escaping @MainActor @Sendable (TelemetryModel) -> Void = { _ in }) -> Scene {
        let real = TelemetryModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let calm = calm, ports = ports
            let model = TelemetryModel(context: context, world: .init(snapshot: { _ in calm }, ports: { ports }, end: { _ in true }), isLive: false,
                                       userName: "jexnator", shown: shown)
            // A history, as if the panel had been open for a while.
            let loads = [0.12, 0.18, 0.1, 0.22, 0.4, 0.31, 0.2, 0.16, 0.28, 0.5, 0.36, 0.22, 0.18, 0.14, 0.2, 0.21]
            for (index, load) in loads.enumerated() {
                var snapshot = calm
                snapshot.cores = calm.cores.map { $0 * load / 0.21 }
                snapshot.graphics = [0.05, 0.08, 0.06, 0.2, 0.14, 0.07][index % 6]
                snapshot.received = [60_000, 90_000, 400_000, 900_000, 700_000, 250_000, 120_000, 520_000, 1_000_000, 760_000, 300_000, 150_000, 380_000, 640_000, 420_000, 1_258_291][index]
                model.take(snapshot)
            }
            model.take(calm)
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("telemetry", shown: [.processor, .heat]),
        scene("telemetry-ports") { $0.area = .ports },
    ]
}
#endif
