#if DEBUG
import AppKit
import DesignKit
import ModuleKit
import ProcessesCore

/// Prepared states of the module for screenshots and the README film. Debug builds only.
/// Invented third-party software stands next to real macOS apps, so no real vendor is ever shown.
@MainActor
public enum ProcessesPreview {
    /// One state of the module, and the root access it is shown under.
    public struct Scene: Sendable {
        public let name: String
        public let root: RootAccess.State
        public let manifest: ModuleManifest

        init(_ name: String, root: RootAccess.State = .off, _ fixture: ProcessesModel.Fixture) {
            self.name = name
            self.root = root
            var fixture = fixture
            for program in fixture.programs where fixture.loads[program.id] == nil {
                // Without root access only the load of what belongs to root is known.
                let isOpen = root == .on || program.processes.contains { $0.uid != 0 }
                fixture.loads[program.id] = loads[program.name].map { Load(cores: $0.cores, memory: isOpen ? $0.memory : nil) }
            }
            let real = ProcessesModule.manifest
            manifest = ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary) {
                ProcessesModel(context: $0, fixture: fixture)
            }
        }
    }

    public static let scenes: [Scene] = {
        let apps = running.filter { $0.kind == .app }
        let huddle = apps[1]
        let vpn = running.first { $0.name == "Tunnel VPN" }!
        let guarded = ProcessesModel.Diagnosis(obstacle: .shielded, guardian: "Tunnel Labs Inc.")
        return [
            Scene("apps", .init(programs: running, selection: [huddle.id, apps[4].id])),
            Scene("background", root: .on, .init(programs: running, tab: .background, selection: [vpn.id])),
            Scene("system", .init(programs: running, tab: .system)),
            Scene("search", .init(programs: running, tab: .background, query: "sync")),
            Scene("hung", .init(programs: running, hung: [apps[4].id])),
            Scene("busy", .init(programs: running, loads: [huddle.id: Load(cores: 2.36, memory: 1_900 << 20)], order: .load)),
            Scene("busy-shown", .init(programs: running, loads: [huddle.id: Load(cores: 2.36, memory: 1_900 << 20)], order: .load, selection: [huddle.id])),
            Scene("frozen", .init(programs: running.map { $0.id == huddle.id ? frozen($0) : $0 }, order: .memory)),
            Scene("gone", .init(programs: running.filter { $0.id != huddle.id }, ended: [gone(huddle)],
                                notice: .init(title: "Huddle is gone.", offer: .restart(huddle.id)))),
            Scene("resists", .init(programs: running, tab: .background,
                                   notice: .init(title: "Tunnel VPN resists.", detail: "It runs as root.", isWarning: true, offer: .unlock))),
            Scene("protected", root: .on, .init(programs: running, diagnoses: [vpn.id: guarded], tab: .background,
                                                notice: .init(title: "Tunnel VPN is protected.",
                                                              detail: "Tunnel Labs Inc. vetoes the kill. Its launch job is off from the next login.", isWarning: true))),
            // The longest headline the app can produce has to stay readable.
            Scene("protected-long", root: .on, .init(programs: running, tab: .background,
                                                     notice: .init(title: "Meridian Endpoint Security Tools is protected.",
                                                                   detail: "Meridian Systems GmbH vetoes the kill. Only its own uninstaller can stop it.", isWarning: true))),
            Scene("blocked", root: .on, .init(programs: running.filter { $0.name != "huddle-updater" }, rules: rules, diagnoses: [vpn.id: guarded], tab: .blocked)),
            Scene("blocked-empty", .init(programs: running, tab: .blocked)),
            Scene("stays-out", root: .on, .init(programs: running.filter { $0.id != huddle.id },
                                                notice: .init(title: "Huddle stays out.", detail: "It gets stopped whenever it tries to start.", offer: .uninstall(huddle.id)))),
            Scene("ended", root: .on, .init(programs: running.filter { $0.id != huddle.id && $0.id != vpn.id }, ended: [gone(vpn, services: 3), gone(huddle)], tab: .ended)),
            Scene("ended-empty", .init(programs: running, tab: .ended)),
        ]
    }()

    /// What the programs take, by name: cores and megabytes.
    private nonisolated static let loads: [String: Load] = [
        "Finder": (0.01, 180), "Huddle": (0.12, 1_420), "Mail": (0.02, 460), "Music": (0.04, 310), "Nimbus Notes": (0, 720), "Safari": (0.23, 3_100), "Terminal": (0.01, 150),
        "Keymap": (0, 40), "Nimbus Sync": (0.06, 230), "PixelShot": (0, 90), "PrintPilot Agent": (0, 60), "Tunnel VPN": (0.03, 140),
        "com.nimbus.syncd": (0.01, 30), "fish": (0, 10), "huddle-updater": (0, 20), "telemetryd": (0.02, 20), "com.tunnel.filter": (0.01, 30),
        "Control Center": (0.01, 90), "Dock": (0, 110), "launchd": (0.01, 20), "loginwindow": (0, 50), "logd": (0.02, 30), "mds": (0.08, 160), "Spotlight": (0, 120),
        "SystemUIServer": (0, 30), "WindowServer": (0.19, 980),
    ].mapValues { Load(cores: $0.0, memory: UInt64($0.1) << 20) }

    /// The same program told to stand still.
    private static func frozen(_ program: Program) -> Program {
        Program(id: program.id, name: program.name, kind: program.kind,
                processes: program.processes.map { ProcessEntry(pid: $0.pid, parent: $0.parent, uid: $0.uid, path: $0.path, isStopped: true) })
    }

    /// A program as it stands on the list once it was force quit, with the jobs that went with it.
    private static func gone(_ program: Program, services: Int = 0) -> Ended {
        let jobs = (0..<services).map { index in
            let isSystem = index == 0, label = "com.example.\(program.name.lowercased().split(separator: " ").first ?? "app").\(["daemon", "service", "agent"][index % 3])"
            return Unloaded(service: LaunchdService(domain: isSystem ? "system" : "gui/501", label: label),
                            file: "/Library/\(isSystem ? "LaunchDaemons" : "LaunchAgents")/\(label).plist", digest: "", program: nil)
        }
        return Ended(target: program.target, name: program.name, isApp: true, at: Date(timeIntervalSince1970: 1_797_775_260), boot: "",
                     processes: program.processes.count, jobs: jobs)
    }

    /// The story the film tells, with the time each frame stays on screen: tick, quit, block.
    public static let film: [(scene: Scene, seconds: Double)] = {
        let huddle = running.first { $0.name == "Huddle" }!
        let banned = running.filter { ["Nimbus Sync", "Tunnel VPN"].contains($0.name) }
        let afterQuit = running.filter { $0.id != huddle.id }
        let afterBlock = afterQuit.filter { program in !banned.contains { $0.id == program.id } }
        let fresh = banned.map { BlockRule(target: $0.target, name: $0.name, bundleID: nil, since: Date(timeIntervalSince1970: 1_797_700_000)) }
        let greeting = ProcessesModel.Notice(title: "Who has to go, jexnator?")
        return [
            (Scene("film", root: .on, .init(programs: running)), 1.2),
            (Scene("film", root: .on, .init(programs: running, selection: [huddle.id])), 0.5),
            (Scene("film", root: .on, .init(programs: afterQuit, ended: [gone(huddle)], notice: .init(title: "Huddle is gone.", offer: .restart(huddle.id)))), 1.8),
            (Scene("film", root: .on, .init(programs: afterQuit, tab: .background, notice: greeting)), 0.8),
            (Scene("film", root: .on, .init(programs: afterQuit, tab: .background, selection: [banned[0].id], notice: greeting)), 0.2),
            (Scene("film", root: .on, .init(programs: afterQuit, tab: .background, selection: Set(banned.map(\.id)), notice: greeting)), 0.5),
            (Scene("film", root: .on, .init(programs: afterBlock, tab: .background, notice: .init(title: "2 programs stay out."))), 1.8),
            (Scene("film", root: .on, .init(programs: afterBlock, rules: (rules.filter { ["Adware Helper", "Stream Deck Lite"].contains($0.name) } + fresh).sorted { $0.name < $1.name },
                                            tab: .blocked)), 2.6),
        ]
    }()

    private static let running: [Program] = {
        var pid: pid_t = 600
        func program(_ executable: String, _ kind: Program.Kind, processes: Int = 1, root: Bool = false, name: String? = nil) -> Program {
            let entries = (0..<processes).map { index -> ProcessEntry in
                pid += 1
                return ProcessEntry(pid: pid, parent: 1, uid: root && index == 0 ? 0 : getuid(), path: executable)
            }
            let id = Location.root(of: executable)
            return Program(id: id, name: name ?? Location.name(of: id), kind: kind, processes: entries)
        }
        func app(_ bundle: String, _ kind: Program.Kind, processes: Int = 1, root: Bool = false, name: String? = nil) -> Program {
            program("\(bundle)/Contents/MacOS/\(Location.name(of: bundle))", kind, processes: processes, root: root, name: name)
        }
        let core = "/System/Library/CoreServices"
        return [
            app("\(core)/Finder.app", .app),
            app("/Applications/Huddle.app", .app, processes: 9),
            app("/System/Applications/Mail.app", .app, processes: 3),
            app("/System/Applications/Music.app", .app),
            app("/Applications/Nimbus Notes.app", .app, processes: 6),
            app("/Applications/Safari.app", .app, processes: 14),
            app("/System/Applications/Utilities/Terminal.app", .app, processes: 4),
            app("/Applications/Keymap.app", .agent),
            app("/Applications/Nimbus Sync.app", .agent, processes: 3, root: true),
            app("/Applications/PixelShot.app", .agent),
            app("/Library/Application Support/PrintPilot/PrintPilot Agent.app", .agent, processes: 2),
            app("/Applications/Tunnel VPN.app", .agent, processes: 2, root: true),
            program("/Library/PrivilegedHelperTools/com.nimbus.syncd", .process, root: true),
            program("/opt/homebrew/bin/fish", .process, processes: 2),
            program("/Library/Application Support/Huddle/huddle-updater", .process),
            program("/Library/Application Support/PrintPilot/telemetryd", .process, root: true),
            program("/Library/SystemExtensions/0B3F/com.tunnel.filter.systemextension/Contents/MacOS/com.tunnel.filter", .process, root: true),
            app("\(core)/ControlCenter.app", .system, name: "Control Center"),
            app("\(core)/Dock.app", .system),
            program("/sbin/launchd", .system, root: true),
            app("\(core)/loginwindow.app", .system),
            program("/usr/libexec/logd", .system, root: true),
            program("/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/Metadata.framework/Versions/A/Support/mds", .system, root: true),
            app("\(core)/Spotlight.app", .system),
            app("\(core)/SystemUIServer.app", .system),
            program("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer", .system, root: true),
        ]
    }()

    private static let rules: [BlockRule] = [
        BlockRule(target: Target(path: "/Applications/Adware Helper.app"), name: "Adware Helper", bundleID: nil,
                  since: Date(timeIntervalSince1970: 1_796_000_000), strikes: 41),
        BlockRule(target: Target(path: "/Library/Application Support/Huddle/huddle-updater"), name: "huddle-updater", bundleID: nil,
                  since: Date(timeIntervalSince1970: 1_797_300_000), strikes: 1),
        BlockRule(target: Target(path: "/Applications/Stream Deck Lite.app"), name: "Stream Deck Lite", bundleID: nil,
                  since: Date(timeIntervalSince1970: 1_797_600_000)),
        BlockRule(target: Target(path: "/Applications/Tunnel VPN.app"), name: "Tunnel VPN", bundleID: nil,
                  since: Date(timeIntervalSince1970: 1_797_700_000), strikes: 7),
    ]

    /// Draws icons for the invented apps, so the screenshots do not show rows of blank placeholders.
    public static func seedIcons() {
        let invented: [(String, String, UInt32)] = [
            ("/Applications/Huddle.app", "video.fill", 0x6E56CF),
            ("/Applications/Nimbus Notes.app", "note.text", 0xE2A336),
            ("/Applications/Keymap.app", "keyboard.fill", 0x5B6B7A),
            ("/Applications/Nimbus Sync.app", "arrow.triangle.2.circlepath", 0x3B82C4),
            ("/Applications/PixelShot.app", "camera.viewfinder", 0xC4533B),
            ("/Library/Application Support/PrintPilot/PrintPilot Agent.app", "printer.fill", 0x4E8F6B),
            ("/Applications/Tunnel VPN.app", "lock.shield.fill", 0x2F7D6D),
            ("/Applications/Adware Helper.app", "megaphone.fill", 0xB0486A),
            ("/Applications/Stream Deck Lite.app", "square.grid.3x3.fill", 0x444B8C),
        ]
        for (path, symbol, colour) in invented {
            let icon = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
                let body = rect.insetBy(dx: 6, dy: 6)
                NSColor(srgbRed: CGFloat(colour >> 16 & 0xFF) / 255, green: CGFloat(colour >> 8 & 0xFF) / 255,
                        blue: CGFloat(colour & 0xFF) / 255, alpha: 1).setFill()
                NSBezierPath(roundedRect: body, xRadius: 12, yRadius: 12).fill()
                let configuration = NSImage.SymbolConfiguration(pointSize: 24, weight: .semibold)
                    .applying(.init(paletteColors: [.white]))
                if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
                    glyph.draw(in: CGRect(x: rect.midX - glyph.size.width / 2, y: rect.midY - glyph.size.height / 2,
                                          width: glyph.size.width, height: glyph.size.height))
                }
                return true
            }
            Icons.seed(icon, for: path)
        }
    }
}
#endif
