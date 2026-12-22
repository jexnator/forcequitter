#if DEBUG
import DesignKit
import Foundation
import ModuleKit
import RadarCore
import SwiftUI

/// A network that exists on paper only, for screenshots. Debug builds only.
@MainActor
public enum RadarPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    /// Addresses from the ranges set aside for documentation, and makers that do not exist.
    static let devices = [
        Device(mac: "02:00:5e:10:00:01", ip: "192.0.2.1", vendor: "Northwind Networks", kind: .router, interface: "en0", latency: 0.0018),
        Device(mac: "02:00:5e:10:00:14", ip: "192.0.2.20", name: "jexnators-MacBook-Pro", kind: .thisMac, interface: "en0", latency: 0, model: "Mac15,6", offers: ["AirPlay"]),
        Device(mac: "02:00:5e:10:00:17", ip: "192.0.2.23", name: "living-room", announcement: "Linux UPnP/1.0 Sonos/80.1", kind: .speaker, interface: "en0", latency: 0.0042,
               offers: ["AirPlay", "Spotify Connect"]),
        Device(mac: "02:00:5e:10:00:1f", ip: "192.0.2.31", name: "office-printer", vendor: "Contoso Imaging", kind: .printer, interface: "en0", latency: 0.0127,
               model: "Contoso Laser 400", offers: ["Printing", "Scanning"]),
        Device(mac: "02:00:5e:10:00:28", ip: "192.0.2.40", kind: .hidden, interface: "en0"),
        Device(mac: "02:00:5e:10:00:29", ip: "192.0.2.41", name: "annas-watch", kind: .watch, interface: "en0"),
        Device(mac: "02:00:5e:10:00:2c", ip: "192.0.2.44", name: "attic-nas", vendor: "Fabrikam Storage", kind: .storage, interface: "en0", latency: 0.0006,
               offers: ["File sharing", "Time Machine"]),
        Device(mac: "02:00:5e:10:00:33", ip: "192.0.2.51", name: "den-tv", vendor: "Adatum Displays", kind: .tv, interface: "en0", latency: 0.0061, model: "Adatum Vision 55",
               offers: ["AirPlay", "Google Cast"]),
        Device(mac: "02:00:5e:10:00:36", ip: "192.0.2.54", name: "hallway-lamp", kind: .home, interface: "en0", latency: 0.0715),
        Device(mac: "02:00:5e:10:00:39", ip: "192.0.2.57", vendor: "Tailspin Devices", kind: .unknown, isNew: true, interface: "en0", latency: 0.038),
    ]

    /// Two that were here earlier: one left a while ago, the other days ago.
    static let gone = [
        Device(mac: "02:00:5e:10:00:3a", ip: "192.0.2.58", name: "Annas MacBook Air", kind: .laptop, interface: "en0", model: "Mac14,2"),
        Device(mac: "02:00:5e:10:00:3d", ip: "192.0.2.61", name: "guest-tablet", kind: .phone, interface: "en0"),
    ]

    /// Measurements of a line that has good and less good days. The last one carries
    /// everything a measurement can say.
    static let speeds: [SpeedResult] = [312, 298, 305, 241, 318, 301, 287, 309, 276, 322, 294, 308].enumerated().map { index, down in
        var result = SpeedResult(date: Date(timeIntervalSince1970: 1_797_000_000 + Double(index) * 86_400), down: down * 1_000_000, up: 74_000_000, latency: 21,
                                 responsiveness: 940, megabytes: 220, interface: "en0",
                                 idle: Spread(median: 21, jitter: 2.4, worst: 27, count: 8), underDownload: Spread(median: 46, jitter: 9, worst: 88, count: 70),
                                 underUpload: Spread(median: 118, jitter: 22, worst: 240, count: 60), endpoint: "defra1-edge-bx-011.aaplimg.com")
        guard index == 11 else { return result }
        result.link = LinkFacts(isWireless: true, rate: 1_200_000_000, signal: -48, noise: -92, channel: 36, band: "5 GHz", width: 80, standard: "Wi-Fi 6")
        result.router = RouterProbe(idle: Spread(median: 1.9, jitter: 0.4, worst: 3.1, count: 4), loaded: Spread(median: 2.6, jitter: 0.9, worst: 5.2, count: 20), asked: 24, lost: 0)
        result.trace = trace
        return result
    }

    /// A run that climbs, holds with a little weather, and then sends.
    static let trace: SpeedTrace = {
        let loading = (0..<24).map { index -> Double in
            let ramp = min(Double(index) / 5, 1), weather = 1 + 0.06 * sin(Double(index) * 1.3) - (index == 15 ? 0.14 : 0)
            return 308_000_000 * ramp * weather
        }
        let sending = (0..<22).map { index -> Double in 74_000_000 * min(Double(index) / 3, 1) * (1 + 0.04 * cos(Double(index) * 0.9)) }
        return SpeedTrace(down: loading + [Double](repeating: 900_000, count: 22), up: [Double](repeating: 1_400_000, count: 24) + sending)
    }()

    private static func scene(_ name: String, look: Look, speeds: [SpeedResult] = speeds, setup: @escaping @MainActor @Sendable (RadarModel) -> Void = { _ in }) -> Scene {
        let real = RadarModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            var world = RadarModel.World()
            world.scan = { look }
            world.canMeasure = true
            world.measure = { ({ nil }, {}) }
            // What the scene says is new was not there before; what is gone was.
            let known = devices.filter { !$0.isNew }, now = Date()
            let model = RadarModel(context: context, world: world, isLive: false,
                                   past: [(known + gone, now.addingTimeInterval(-6 * 86_400)), (known + gone.prefix(1), now.addingTimeInterval(-2.4 * 3600))], speeds: speeds)
            setup(model)
            return model
        })
    }

    /// Everything a measurement says, at full length: for the eye of whoever changes it.
    public static func speedSheet() -> AnyView {
        var world = RadarModel.World()
        world.scan = { .offline }
        world.canMeasure = true
        let context = ModuleContext(host: ModuleHost(root: .off), directory: FileManager.default.temporaryDirectory.appending(path: "forcequitter-preview-speed"), pulse: Pulse())
        let model = RadarModel(context: context, world: world, isLive: false, speeds: speeds)
        model.area = .speed
        return AnyView(SpeedView(model: model).frame(width: 380).background(Theme.canvas).fontDesign(.rounded))
    }

    public static let scenes: [Scene] = [
        scene("radar", look: .devices(devices)),
        // One device picked, with what a closer look found and a few answers to a ping.
        scene("radar-picked", look: .devices(devices)) { model in
            model.select(devices[6].id)
            model.show(pinging: RadarModel.Pinging(device: devices[6].id, answers: [0.0006, 0.0009, nil, 0.0007, 0.0006], isRunning: false),
                       services: [devices[6].id: Service.known.filter { [80, 445, 22].contains($0.port) }])
        },
        scene("radar-pro", look: .devices(devices)) { model in
            model.setDetails(true)
            model.name(devices[7], "Den TV")
            model.bar(devices[7], true)
            model.select(devices[7].id)
        },
        // Without root access: only who answers is seen, and none of them has a hardware address.
        scene("radar-partial", look: .devices(devices.filter { $0.latency != nil }.map { device in
            var seen = Device(mac: nil, ip: device.ip, name: device.name, kind: device.kind == .unknown && device.name == nil ? .unknown : device.kind, interface: device.interface, latency: device.latency)
            seen.offers = device.offers
            return seen
        })),
        // The end of the list: who was here before.
        scene("radar-away", look: .devices(Array(devices.prefix(4)))) { model in
            model.select(gone[0].id)
        },
        scene("radar-blocked", look: .blocked),
        scene("radar-speed", look: .devices(devices)) { $0.area = .speed },
        // Before the first measurement.
        scene("radar-speed-first", look: .devices(devices), speeds: []) { $0.area = .speed },
        // In the middle of a run, on the way down.
        scene("radar-speed-live", look: .devices(devices)) { model in
            model.area = .speed
            model.showRun(down: Array(trace.down.prefix(14)), up: Array(trace.up.prefix(14)))
        },
    ]
}
#endif
