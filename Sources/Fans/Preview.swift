#if DEBUG
import FansCore
import Hardware
import ModuleKit

/// Fans that turn on paper only, for screenshots. Debug builds only.
@MainActor
public enum FansPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    static func world(speeds: [Double] = [0, 0], isHeld: Bool = false, heat: Double = 58, report: FanReport = FanReport(state: .held)) -> FansModel.World {
        FansModel.World(read: {
            (zip(speeds, [5779.0, 6241]).map { Fan(speed: $0, minimum: 1200, maximum: $1, isHeld: isHeld) }, heat)
        }, connect: { _ in
            HelperLine(send: { _ in report }, close: {})
        }, ask: { _ in report })
    }

    private static func scene(_ name: String, world: FansModel.World, setup: @escaping @MainActor @Sendable (FansModel) async -> Void = { _ in }) -> Scene {
        let real = FansModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = FansModel(context: context, world: world, isLive: false)
            Task { await setup(model) }
            return model
        })
    }

    /// Moves the sliders once the fans were read, and lets go of them unless told otherwise.
    private static func slide(_ model: FansModel, _ shares: [Double], isLetGo: Bool = true) async {
        while model.fans.isEmpty { await Task.yield() }
        for (fan, share) in shares.enumerated() { model.move(fan, to: share) }
        if isLetGo { model.letGo() }
    }

    public static let scenes: [Scene] = [
        scene("fans", world: world(speeds: [2310, 2494], heat: 71)),
        scene("fans-quiet", world: world(speeds: [2540, 2690], isHeld: true, heat: 88, report: FanReport(state: .held, targets: [2574, 2712], isGuarding: true, hottest: 88))) { $0.choose(.quiet) },
        scene("fans-cool", world: world(speeds: [2980, 3170], isHeld: true, heat: 67, report: FanReport(state: .held, targets: [3240, 3445], hottest: 67))) { $0.choose(.cool) },
        scene("fans-full", world: world(speeds: [5702, 6188], isHeld: true, heat: 63, report: FanReport(state: .held, targets: [5779, 6241], hottest: 63))) { $0.choose(.full) },
        scene("fans-own", world: world(speeds: [2480, 4305], isHeld: true, heat: 62, report: FanReport(state: .held, targets: [3050, 4300], hottest: 62))) { await slide($0, [0.404, 0.615]) },
        scene("fans-alike", world: world(speeds: [3035, 3210], isHeld: true, heat: 54, report: FanReport(state: .held, targets: [3050, 3200], hottest: 54))) { await slide($0, [0.4, 0.4]) },
        scene("fans-sliding", world: world(speeds: [2310, 2494], heat: 71)) { await slide($0, [0.72], isLetGo: false) },
        scene("fans-stranger", world: world(speeds: [3400, 3400], isHeld: true, heat: 66, report: FanReport(state: .system))),
    ]
}
#endif
