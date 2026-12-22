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

    /// The same Mac while something is being built.
    static let busy: Snapshot = {
        var snapshot = calm
        snapshot.cores = [0.92, 0.88, 0.97, 0.95, 0.9, 0.86, 0.83, 0.79, 0.7, 0.62]
        snapshot.temperatures = Temperatures(processor: 91, graphics: 58, battery: 31, storage: 39)
        snapshot.fans = [Fan(speed: 2412, minimum: 1200, maximum: 5779), Fan(speed: 2590, minimum: 1200, maximum: 6241)]
        return snapshot
    }()

    static let tight: Snapshot = {
        var snapshot = calm
        (snapshot.memoryUsed, snapshot.pressure, snapshot.swapUsed) = (32_853_000_000, .warning, 3 << 30)
        return snapshot
    }()

    static func takers(processor: [(String, Double)] = [], graphics: [(String, Double)] = [("Lanternfish", 0.06)], memory: [(String, Double)] = [("Paperboat", 3.2), ("Lanternfish", 1.9)],
                       network: [(String, Double)] = [("Nimbus Sync", 1_190_000)]) -> Takers {
        func named(_ list: [(String, Double)], times unit: Double = 1) -> [Taker] { list.map { Taker(path: "/Applications/\($0.0).app", name: $0.0, amount: $0.1 * unit) } }
        var takers = Takers()
        (takers.processor, takers.graphics, takers.memory, takers.network) = (named(processor), named(graphics), named(memory, times: 1_073_741_824), named(network))
        return takers
    }

    static let ports = [
        ListeningPort(port: 3000, pid: 4821, path: "/opt/homebrew/bin/node", isLocal: true, folder: NSHomeDirectory() + "/code/shop"),
        ListeningPort(port: 5000, pid: 611, path: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter", isLocal: false),
        ListeningPort(port: 5432, pid: 911, path: "/opt/homebrew/bin/postgres", isLocal: true, folder: "/opt/homebrew/var/postgresql@17"),
        ListeningPort(port: 7788, pid: 702, path: "/usr/libexec/nimbusd", isLocal: true, isOwn: false),
        ListeningPort(port: 8080, pid: 5302, path: "/usr/bin/python3", isLocal: false, folder: NSHomeDirectory() + "/Downloads"),
        ListeningPort(port: 49_312, pid: 588, path: "/usr/libexec/rapportd", isLocal: false),
    ]

    private static func scene(_ name: String, _ look: Snapshot = calm, _ takers: Takers = takers(), shown: Set<TelemetryModel.Reading> = [],
                              setup: @escaping @MainActor @Sendable (TelemetryModel) -> Void = { _ in }) -> Scene {
        let real = TelemetryModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let ports = ports
            // In a picture every other module is there to lead to.
            context.host.onWay = { _, _ in {} }
            let model = TelemetryModel(context: context, world: .init(snapshot: { _ in look }, takers: { _ in takers }, ports: { ports }, end: { _ in true }), isLive: false,
                                       userName: "jexnator", shown: shown)
            // A history, as if the panel had been open for a while.
            let loads = [0.12, 0.18, 0.1, 0.22, 0.4, 0.31, 0.2, 0.16, 0.28, 0.5, 0.36, 0.22, 0.18, 0.14, 0.2, 0.21]
            let rates = [60, 90, 400, 900, 700, 250, 120, 520, 1000, 760, 300, 150, 380, 640, 420, 1230]
            for index in 0..<44 {
                var snapshot = calm
                snapshot.cores = calm.cores.map { $0 * loads[index % 16] / 0.21 }
                snapshot.graphics = [0.05, 0.08, 0.06, 0.2, 0.14, 0.07][index % 6]
                snapshot.received = Double(rates[(index + 4) % 16]) * 1024
                snapshot.sent = Double(rates[(index * 3) % 16]) * 200
                model.take(snapshot)
            }
            model.take(look)
            model.take(takers)
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("telemetry", shown: [.processor, .heat]),
        scene("telemetry-busy", busy, takers(processor: [("Lanternfish", 5.2), ("Paperboat", 0.8)])),
        scene("telemetry-tight", tight, takers(processor: [("Paperboat", 0.4)], graphics: [], memory: [("Paperboat", 14.6), ("Lanternfish", 5.1)], network: [])),
        scene("telemetry-ports") { $0.area = .ports },
        scene("telemetry-bar", shown: [.processor, .heat]) { $0.area = .bar },
    ]
}
#endif
