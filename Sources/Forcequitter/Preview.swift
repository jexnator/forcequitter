#if DEBUG
import AppKit
import DesignKit
import ModuleKit
import ProcessesCore
import SwiftUI
import UniformTypeIdentifiers

/// Renders the panel with fixed content into image files: `Forcequitter --render <directory>`.
/// Debug builds only. Produces the README pictures and the app icon, and lets every state be
/// checked without touching a real process.
@MainActor
enum Preview {
    static func renderIfRequested() -> Bool {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--render"), arguments.indices.contains(flag + 1) else { return false }
        let directory = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        seedIcons()
        for (name, fixture) in scenes {
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = PanelView(model: AppModel(fixture: fixture))
                let suffix = appearance == .darkAqua ? "dark" : "light"
                write(render(view, size: Theme.panelSize, appearance: appearance), to: directory.appending(path: "\(name)-\(suffix).png"))
            }
        }
        // The same panel as a short film for the README: tick, quit, block.
        writeGIF(demo.map { fixture, seconds in
            (render(Backdrop(model: AppModel(fixture: fixture)), size: Backdrop.size, appearance: .darkAqua), seconds)
        }, to: directory.appending(path: "demo.gif"))
        write(render(AppIcon(), size: CGSize(width: 512, height: 512), appearance: .darkAqua), to: directory.appending(path: "icon.png"))
        write(render(MenuBarSample(), size: CGSize(width: 120, height: 24), appearance: .aqua), to: directory.appending(path: "menubar.png"))
        return true
    }

    /// Hosts the view in an off-screen window and draws it into a bitmap with two pixels per point,
    /// whatever display the build machine has.
    static func render(_ view: some View, size: CGSize, appearance: NSAppearance.Name) -> NSBitmapImageRep? {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = .clear
        window.isOpaque = false
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()
        // Lazy stacks and icons settle on the next run loop turns.
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        bitmap?.size = size
        if let bitmap { host.cacheDisplay(in: host.bounds, to: bitmap) }
        window.orderOut(nil)
        return bitmap
    }

    private static func write(_ bitmap: NSBitmapImageRep?, to url: URL) {
        guard let data = bitmap?.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: url)
    }

    private static func writeGIF(_ frames: [(NSBitmapImageRep?, Double)], to url: URL) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for case (let bitmap?, let seconds) in frames {
            guard let image = bitmap.cgImage else { continue }
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: seconds]] as CFDictionary)
        }
        CGImageDestinationFinalize(destination)
    }

    // MARK: Fixtures

    private static let scenes: [(String, AppModel.Fixture)] = {
        let apps = running.filter { $0.kind == .app }
        let huddle = apps[1]
        let vpn = running.first { $0.name == "Tunnel VPN" }!
        let guarded = AppModel.Diagnosis(obstacle: .shielded, guardian: "Tunnel Labs Inc.")
        return [
            ("apps", .init(programs: running, selection: [huddle.id, apps[4].id])),
            ("background", .init(programs: running, root: .on, tab: .background, selection: [vpn.id])),
            ("system", .init(programs: running, tab: .system)),
            ("search", .init(programs: running, tab: .background, query: "sync")),
            ("gone", .init(programs: running.filter { $0.id != huddle.id },
                           notice: .init(title: "Huddle is gone.", reopen: URL(fileURLWithPath: huddle.id)))),
            ("resists", .init(programs: running, tab: .background,
                              notice: .init(title: "Tunnel VPN resists.", detail: "It runs as root. Unlock root access at the top right.", isWarning: true))),
            ("protected", .init(programs: running, diagnoses: [vpn.id: guarded], root: .on, tab: .background,
                                notice: .init(title: "Tunnel VPN is protected.",
                                              detail: "Tunnel Labs Inc. vetoes the kill. Its launch job is off from the next login.", isWarning: true))),
            // The longest headline the app can produce has to stay readable.
            ("protected-long", .init(programs: running, root: .on, tab: .background,
                                     notice: .init(title: "Meridian Endpoint Security Tools is protected.",
                                                   detail: "Meridian Systems GmbH vetoes the kill. Only its own uninstaller can stop it.", isWarning: true))),
            ("blocked", .init(programs: running.filter { $0.name != "huddle-updater" }, rules: rules, diagnoses: [vpn.id: guarded],
                              root: .on, tab: .blocked)),
            ("blocked-empty", .init(programs: running, tab: .blocked)),
        ]
    }()

    /// The story the animation tells, with the time each frame stays on screen.
    private static let demo: [(AppModel.Fixture, Double)] = {
        let huddle = running.first { $0.name == "Huddle" }!
        let banned = running.filter { ["Nimbus Sync", "Tunnel VPN"].contains($0.name) }
        let afterQuit = running.filter { $0.id != huddle.id }
        let afterBlock = afterQuit.filter { program in !banned.contains { $0.id == program.id } }
        let fresh = banned.map { BlockRule(target: $0.target, name: $0.name, bundleID: nil, since: Date(timeIntervalSince1970: 1_797_700_000)) }
        return [
            (.init(programs: running), 1.5),
            (.init(programs: running, selection: [huddle.id]), 1.0),
            (.init(programs: afterQuit, notice: .init(title: "Huddle is gone.", reopen: URL(fileURLWithPath: huddle.id))), 1.8),
            (.init(programs: afterQuit, root: .on, tab: .background, notice: .init(title: "Who has to go, jexnator?")), 1.0),
            (.init(programs: afterQuit, root: .on, tab: .background, selection: Set(banned.map(\.id)), notice: .init(title: "Who has to go, jexnator?")), 1.1),
            (.init(programs: afterBlock, root: .on, tab: .background, notice: .init(title: "2 programs stay out.")), 1.8),
            (.init(programs: afterBlock, rules: (rules.filter { ["Adware Helper", "Stream Deck Lite"].contains($0.name) } + fresh).sorted { $0.name < $1.name },
                   root: .on, tab: .blocked), 2.6),
        ]
    }()

    /// Invented third-party software next to real macOS apps; no real vendor is shown in the README.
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
    private static func seedIcons() {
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
        let executable = NSWorkspace.shared.icon(for: .unixExecutable)
        for program in running where program.kind == .process { Icons.seed(executable, for: program.id) }
        for rule in rules where !Location.isBundle(rule.id) { Icons.seed(executable, for: rule.id) }
    }
}

/// The panel on an opaque stage. A GIF has no soft transparency, so the rounded corners need a background.
private struct Backdrop: View {
    static let size = CGSize(width: Theme.panelSize.width + 56, height: Theme.panelSize.height + 56)
    let model: AppModel

    var body: some View {
        PanelView(model: model)
            .frame(width: Theme.panelSize.width, height: Theme.panelSize.height)
            .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(LinearGradient(colors: [Color(dark: 0x35214F, light: 0x35214F), Color(dark: 0x141414, light: 0x141414)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

/// The app icon on Apple's grid: a rounded square of 824 units on a 1024 canvas, drawn at half size.
private struct AppIcon: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 92, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(dark: 0x2B2B2A, light: 0x2B2B2A), Color(dark: 0x121212, light: 0x121212)],
                                      startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                               lineWidth: 2)
            // The switch stands proud of the panel: lit from above, with a shadow below.
            Mark.Plate()
                .fill(LinearGradient(colors: [Color(dark: 0xA067DA, light: 0xA067DA), Color(dark: 0x7B42BC, light: 0x7B42BC)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 262, height: 262)
                .shadow(color: .black.opacity(0.45), radius: 12, y: 8)
                .overlay(Mark.Symbol().fill(Theme.onSignal))
        }
        .frame(width: 412, height: 412)
        // Flattened first: otherwise every layer casts its own shadow, also onto the switch.
        .compositingGroup()
        .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
        .frame(width: 512, height: 512)
    }
}

/// The status item at its real size, idle and lit, to judge it at 18 points.
private struct MenuBarSample: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(nsImage: Mark.statusImage(lit: false))
            Image(nsImage: Mark.statusImage(lit: true))
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
        }
        .foregroundStyle(.black)
        .frame(width: 120, height: 24)
        .background(Color(white: 0.92))
    }
}
#endif
