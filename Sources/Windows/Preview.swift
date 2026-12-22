#if DEBUG
import Foundation
import ModuleKit
import WindowsCore

/// A desk that exists on paper only, for screenshots. Debug builds only.
@MainActor
public enum WindowsPreview {
    public struct Scene: Sendable {
        public let name: String
        public let manifest: ModuleManifest
    }

    /// Two displays and a handful of windows that go nowhere.
    struct Paper: WindowSystem {
        static let wide = Desk(identity: DeskIdentity(vendor: 1, model: 34, serial: 7), name: "Meridian 34 Ultrawide",
                               frame: CGRect(x: 0, y: 0, width: 3440, height: 1440), visible: CGRect(x: 0, y: 25, width: 3440, height: 1415), isMain: true)
        static let lid = Desk(identity: DeskIdentity(vendor: 2, model: 14, serial: 0), name: "Built-in Display",
                              frame: CGRect(x: 3440, y: 458, width: 1512, height: 982), visible: CGRect(x: 3440, y: 496, width: 1512, height: 944))

        static func window(_ ticket: Int, _ app: String, _ path: String, _ title: String, _ frame: CGRect, isMinimized: Bool = false, on desktop: String? = nil) -> OpenWindow {
            OpenWindow(ticket: ticket, app: "paper." + app.lowercased(), appName: app, appPath: path, title: title, frame: frame, isMinimized: isMinimized, desktop: desktop)
        }

        static let open = [
            window(1, "Safari", "/Applications/Safari.app", "Release notes", CGRect(x: 0, y: 25, width: 1147, height: 1415), on: "one"),
            window(2, "Terminal", "/System/Applications/Utilities/Terminal.app", "build", CGRect(x: 1147, y: 25, width: 1146, height: 707), on: "one"),
            window(3, "Notes", "/System/Applications/Notes.app", "Ideas", CGRect(x: 1147, y: 732, width: 1146, height: 708), on: "one"),
            window(4, "Mail", "/System/Applications/Mail.app", "Inbox", CGRect(x: 2293, y: 25, width: 1147, height: 1415), on: "two"),
            window(5, "Calendar", "/System/Applications/Calendar.app", "Week", CGRect(x: 3440, y: 496, width: 1512, height: 944), on: "lid"),
            window(6, "Music", "/System/Applications/Music.app", "Listen Now", CGRect(x: 3700, y: 640, width: 900, height: 620), isMinimized: true, on: "lid"),
        ]

        var isAllowed = true
        func askForAccess() {}
        func setup() -> Setup { Setup([Self.wide, Self.lid]) }
        var reachesEveryDesktop: Bool { true }
        func windows(everywhere: Bool) -> [OpenWindow] { isAllowed ? Self.open : [] }
        func front() -> OpenWindow? { windows(everywhere: false).first }
        func move(_ ticket: Int, to frame: CGRect) -> Bool { true }
        func setMinimized(_ isMinimized: Bool, _ ticket: Int) -> Bool { true }
        func raise(_ ticket: Int) {}
        var bringsApps: Bool { true }
        func desktops() -> [Desktop] {
            [Desktop(name: "one", display: "wide", isInFront: true), Desktop(name: "two", display: "wide", isInFront: false), Desktop(name: "lid", display: "lid", isInFront: true)]
        }
        func desktop(of ticket: Int) -> String? { Self.open.first { $0.ticket == ticket }?.desktop }
        func bring(appOf ticket: Int, to desktop: String) -> Bool { true }
        func isRunning(_ app: String) -> Bool { true }
        func path(of app: String) -> String? { app == "paper.facetime" ? "/System/Applications/FaceTime.app" : Self.open.first { $0.app == app }?.appPath }
        func open(_ app: String) async -> Bool { true }
        var isAttended: Bool { true }
        func watch(_ what: Attention, _ onChange: @escaping @Sendable () -> Void) -> @Sendable () -> Void { {} }
    }

    /// Three profiles: one made for this desk, one with two windows, one from another desk.
    static var profiles: [Profile] {
        let setup = Setup([Paper.wide, Paper.lid]), date = Date(timeIntervalSince1970: 1_800_000_000)
        func variant(_ windows: [OpenWindow], on setup: Setup, comesBack: Bool? = nil) -> [String: Profile.Variant] {
            [setup.key: Profile.Variant(setup: setup.title, placements: Arranger.capture(windows, in: setup), savedAt: date, comesBack: comesBack)]
        }
        let office = Setup([Desk(identity: DeskIdentity(vendor: 3, model: 27, serial: 1), name: "Office 27", frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), isMain: true)])
        let call = [Paper.window(1, "FaceTime", "", "Call", CGRect(x: 0, y: 0, width: 1280, height: 1440)), Paper.window(2, "Notes", "", "Minutes", CGRect(x: 1280, y: 0, width: 1280, height: 1440))]
        return [
            Profile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID(), name: "Work", variants: variant(Paper.open, on: setup, comesBack: true)),
            Profile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002") ?? UUID(), name: "Writing",
                    variants: variant([Paper.window(1, "Notes", "", "Draft", CGRect(x: 860, y: 25, width: 1720, height: 1415)),
                                       Paper.window(3, "Mail", "", "Inbox", CGRect(x: 1400, y: 225, width: 1500, height: 1015)),
                                       Paper.window(2, "Safari", "", "Sources", CGRect(x: 3440, y: 496, width: 1512, height: 944))], on: setup)),
            Profile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003") ?? UUID(), name: "Call", variants: variant(call, on: office)),
        ]
    }

    private static func scene(_ name: String, area: WindowsModel.Area, profiles: [Profile] = profiles, isAllowed: Bool = true,
                              prepare: @escaping @MainActor @Sendable (WindowsModel) -> Void = { _ in }) -> Scene {
        let real = WindowsModule.manifest
        return Scene(name: name, manifest: ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) { context in
            let model = WindowsModel(context: context, world: WindowsModel.World(system: Paper(isAllowed: isAllowed)), profiles: profiles)
            model.area = area
            prepare(model)
            return model
        })
    }

    public static let scenes: [Scene] = [
        scene("windows", area: .profiles) { $0.pickProfile($0.profiles.first?.id) },
        scene("windows-second", area: .profiles) { $0.pickProfile($0.profiles[1].id) },
        scene("windows-other-desk", area: .profiles) { $0.pickProfile($0.profiles[2].id) },
        scene("windows-name", area: .profiles) { $0.keepNow() },
        scene("windows-places", area: .places) { $0.pick(2); $0.pointed = .tile(.leftHalf) },
        scene("windows-places-rest", area: .places),
        scene("windows-empty", area: .profiles, profiles: []),
        scene("windows-shut", area: .profiles, isAllowed: false),
    ]
}
#endif
