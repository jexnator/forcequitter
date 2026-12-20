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

    static func world(speeds: [Double] = [0, 0], heat: Double = 58, report: FanReport = FanReport(state: .held, targets: [5779, 6241])) -> FansModel.World {
        FansModel.World(read: {
            (zip(speeds, [5779.0, 6241]).map { Fan(speed: $0, minimum: 1200, maximum: $1) }, heat)
        }, connect: { _ in
            FansModel.Line(send: { _ in report }, close: {})
        }, ask: { _ in report })
    }

    private static func scene(_ name: String, world: FansModel.World, setup: @escaping @MainActor @Sendable (FansModel) -> Void = { _ in }) -> Scene {
        let real = FansModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = FansModel(context: context, world: world, isLive: false)
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("fans", world: world()),
        scene("fans-full", world: world(speeds: [5702, 6188], heat: 71)) { $0.choose(.full) },
    ]
}
#endif
