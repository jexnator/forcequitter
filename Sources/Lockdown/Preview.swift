#if DEBUG
import Foundation
import LockdownCore
import ModuleKit
import SoundCore
import SwiftUI
import ToolsCore

/// A lockdown that touches nothing, for screenshots. Debug builds only.
@MainActor
public enum LockdownPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
        public var hasRoot = true
    }

    /// One microphone and one pair of speakers that only exist here.
    private final class Desk: SoundSystem, @unchecked Sendable {
        private let lock = NSLock()
        private var devices: [Direction: SoundDevice] = [.output: SoundDevice(id: 1, name: "Studio Headphones", volume: 0.5, isMuted: false, isDefault: true),
                                                         .input: SoundDevice(id: 2, name: "Podcast Mic", volume: 0.7, isMuted: false, isDefault: true)]

        func devices(_ direction: Direction) -> [SoundDevice] { lock.withLock { devices[direction].map { [$0] } ?? [] } }
        func cameras() -> [Camera] { [] }
        func programs() -> [Program]? { [] }
        func choose(_ device: UInt32, for direction: Direction) -> Bool { true }
        func setVolume(_ volume: Double, of device: UInt32, _ direction: Direction) -> Bool { true }
        func setMuted(_ isMuted: Bool, of device: UInt32, _ direction: Direction) -> Bool { lock.withLock { devices[direction]?.isMuted = isMuted } != nil }
        func watch(_ what: Attention, _ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void { {} }
    }

    private static let mail = LockApp(id: "com.apple.mail", name: "Mail", path: "/System/Applications/Mail.app")
    private static let notes = LockApp(id: "com.apple.Notes", name: "Notes", path: "/System/Applications/Notes.app")
    private static let calendar = LockApp(id: "com.apple.iCal", name: "Calendar", path: "/System/Applications/Calendar.app")

    private static func world(volumes: [String], stuck: Bool, needsBluetooth: Bool, hurdle: BluetoothSwitch.Hurdle?) -> LockdownModel.World {
        let drives = volumes.map { Volume(url: URL(fileURLWithPath: "/Volumes/\($0)"), name: $0) }
        return LockdownModel.World(lockScreen: {}, onUnlock: { _ in {} }, system: Desk(), display: .none, clearClipboard: {},
                                   apps: { [calendar, mail, notes] }, app: { id in [calendar, mail, notes].first { $0.id == id } }, quit: { _, _ in },
                                   volumes: { drives }, eject: { _ in !stuck }, wifi: { true }, setWifi: { _, _ in true },
                                   bluetooth: BluetoothSwitch(hurdle: { hurdle }), needsBluetooth: { needsBluetooth },
                                   helper: { call in LockdownCall.Reply(shield: ShieldReport(isUp: call != .unblock), wifi: false) },
                                   boot: { "" }, authenticate: { _ in true })
    }

    private static func scene(_ name: String, hasRoot: Bool = true, volumes: [String] = ["Field Drive"], stuck: Bool = false, needsBluetooth: Bool = false, hurdle: BluetoothSwitch.Hurdle? = nil,
                              setup: @escaping @MainActor @Sendable (LockdownModel) -> Void = { _ in }) -> Scene {
        let real = LockdownModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = LockdownModel(context: context, world: world(volumes: volumes, stuck: stuck, needsBluetooth: needsBluetooth, hurdle: hurdle), isLive: false)
            setup(model)
            return model
        }, hasRoot: hasRoot)
    }

    public static let scenes: [Scene] = [
        scene("lockdown") { $0.setQuits(mail, true) },
        scene("lockdown-first", hasRoot: false, volumes: [], hurdle: .unasked),
        scene("lockdown-open", hasRoot: false, volumes: [], needsBluetooth: true),
        scene("lockdown-sealed", volumes: []) { $0.set(.mutes, false); $0.seal() },
        scene("lockdown-gaps", hasRoot: false, stuck: true) { $0.set(.mutes, false); $0.seal() },
        scene("lockdown-muted") { $0.lock() },
        scene("lockdown-apps") { $0.setQuits(mail, true); $0.setQuits(notes, true); $0.showsApps = true },
    ]
}
#endif
