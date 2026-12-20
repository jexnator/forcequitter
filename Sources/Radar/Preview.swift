#if DEBUG
import Foundation
import ModuleKit
import RadarCore

/// A network that exists on paper only, for screenshots. Debug builds only.
@MainActor
public enum RadarPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    /// Addresses from the ranges set aside for documentation, and makers that do not exist.
    static let devices = [
        Device(mac: "02:00:5e:10:00:01", ip: "192.0.2.1", vendor: "Northwind Networks", kind: .router),
        Device(mac: "02:00:5e:10:00:14", ip: "192.0.2.20", name: "jexnators-MacBook-Pro", kind: .thisMac),
        Device(mac: "02:00:5e:10:00:17", ip: "192.0.2.23", name: "living-room", announcement: "Linux UPnP/1.0 Sonos/80.1", kind: .speaker),
        Device(mac: "02:00:5e:10:00:1f", ip: "192.0.2.31", name: "office-printer", vendor: "Contoso Imaging", kind: .printer),
        Device(mac: "02:00:5e:10:00:28", ip: "192.0.2.40", kind: .hidden),
        Device(mac: "02:00:5e:10:00:29", ip: "192.0.2.41", name: "annas-watch", kind: .watch),
        Device(mac: "02:00:5e:10:00:2c", ip: "192.0.2.44", name: "attic-nas", vendor: "Fabrikam Storage", kind: .storage),
        Device(mac: "02:00:5e:10:00:39", ip: "192.0.2.57", vendor: "Tailspin Devices", kind: .unknown, isNew: true),
    ]

    /// Measurements of a line that has good and less good days.
    static let speeds: [SpeedResult] = [312, 298, 305, 241, 318, 301, 287, 309].enumerated().map { index, down in
        SpeedResult(date: Date(timeIntervalSince1970: 1_797_000_000 + Double(index) * 86_400), down: down * 1_000_000, up: 74_000_000, latency: 21,
                    responsiveness: 940, megabytes: 420, interface: "en0")
    }

    private static func scene(_ name: String, look: Look, setup: @escaping @MainActor @Sendable (RadarModel) -> Void = { _ in }) -> Scene {
        let real = RadarModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            var world = RadarModel.World()
            // Marks what the scene says is new, instead of what a first look would mark.
            world.scan = { look }
            world.canMeasure = true
            world.measure = { ({ nil }, {}) }
            let model = RadarModel(context: context, world: world, isLive: false, seen: devices.filter { !$0.isNew }.map(\.mac), speeds: speeds)
            setup(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("radar", look: .devices(devices)),
        scene("radar-pro", look: .devices(devices)) { $0.area = .details },
        scene("radar-blocked", look: .blocked),
        scene("radar-speed", look: .devices(devices)) { $0.area = .speed },
    ]
}
#endif
