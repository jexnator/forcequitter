#if DEBUG
import AppKit
import Battery
import Boost
import Capture
import DesignKit
import Displays
import Fans
import Launcher
import Lockdown
import ModuleKit
import Observation
import Processes
import Radar
import Sound
import Storage
import SwiftUI
import Telemetry
import Tools
import UniformTypeIdentifiers
import Windows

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
        // A word after the folder renders only the pictures with that word in their name.
        let only = arguments.indices.contains(flag + 2) ? arguments[flag + 2] : nil
        func wanted(_ name: String) -> Bool { only.map(name.contains) ?? true }
        ProcessesPreview.seedIcons()

        var scenes = ProcessesPreview.scenes.map { ($0.name, suite(around: $0.manifest, root: $0.root)) }
        scenes += TelemetryPreview.scenes.map { ($0.name, suite(around: $0.manifest)) }
        scenes += DisplaysPreview.scenes.map { ($0.name, suite(around: $0.manifest)) }
        scenes += WindowsPreview.scenes.map { ($0.name, suite(around: $0.manifest)) }
        scenes += SoundPreview.scenes.map { ($0.name, suite(around: $0.manifest)) }
        scenes += BatteryPreview.scenes.map { ($0.name, suite(around: $0.manifest, root: .on)) }
        scenes += FansPreview.scenes.map { ($0.name, suite(around: $0.manifest, root: .on)) }
        scenes += BoostPreview.scenes.map { ($0.name, suite(around: $0.manifest, root: .on)) }
        scenes += CapturePreview.scenes.map { ($0.name, suite(around: $0.manifest)) }
        scenes += RadarPreview.scenes.map { ($0.name, suite(around: $0.manifest)) }
        scenes += LockdownPreview.scenes.map { ($0.name, suite(around: $0.manifest, root: $0.hasRoot ? .on : .off)) }
        scenes += StoragePreview.scenes.map { ($0.name, suite(around: $0.manifest)) }
        scenes += ToolsPreview.scenes.map { ($0.name, suite(around: $0.manifest)) }
        scenes += shellScenes
        // The list of shortcuts with one that was changed, one that waits for keys and one without any.
        if let capture = CapturePreview.scenes.first {
            let shell = shell([ProcessesPreview.scenes[0].manifest, TelemetryPreview.scenes[0].manifest, capture.manifest])
            shell.host.shortcuts.set(Shortcut.shiftCommand(49, "Space"), for: ShellModel.paletteShortcut)
            shell.host.shortcuts.set(Shortcut.shiftCommand(1, "S", control: true), for: "capture.screen")
            shell.host.shortcuts.set(nil, for: "capture.text")
            shell.openShortcuts()
            scenes.append(("shortcuts", shell))
            let waiting = self.shell([ProcessesPreview.scenes[0].manifest, TelemetryPreview.scenes[0].manifest, capture.manifest])
            waiting.openShortcuts()
            waiting.host.shortcuts.record("capture.pick")
            scenes.append(("shortcuts-recording", waiting))
        }
        for (name, shell) in scenes where wanted(name) {
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let suffix = appearance == .darkAqua ? "dark" : "light"
                // A list that is longer than the panel is drawn on a taller one, to be read in one
                // piece: the list of modules always, any other scene if a height is asked for.
                let asked = ProcessInfo.processInfo.environment["FORCEQUITTER_RENDER_HEIGHT"].flatMap(Double.init)
                let size = CGSize(width: Theme.panelSize.width, height: asked ?? (name == "check-roster-off" ? 1_240 : Theme.panelSize.height))
                write(render(panel(of: shell), size: size, appearance: appearance), to: directory.appending(path: "\(name)-\(suffix).png"))
            }
        }
        // The editor is a window of its own, and its tools also stand under a fresh capture.
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let suffix = appearance == .darkAqua ? "dark" : "light"
            if wanted("editor"), let editor = CapturePreview.editor() {
                write(render(editor, size: CGSize(width: 960, height: 680), appearance: appearance), to: directory.appending(path: "editor-\(suffix).png"))
            }
            if wanted("toolbar"), let toolbar = CapturePreview.toolbar() {
                write(render(toolbar, size: CGSize(width: 914, height: 124), appearance: appearance), to: directory.appending(path: "toolbar-\(suffix).png"))
            }
            if wanted("slips"), let slips = CapturePreview.slips() {
                write(render(slips.view, size: slips.size, appearance: appearance), to: directory.appending(path: "slips-\(suffix).png"))
            }
            if wanted("toolbar-loose"), let toolbar = CapturePreview.looseToolbar() {
                write(render(toolbar, size: CGSize(width: 914, height: 84), appearance: appearance), to: directory.appending(path: "toolbar-loose-\(suffix).png"))
            }
        }
        if wanted("clean-mode") {
            write(render(ToolsPreview.sign, size: CGSize(width: 960, height: 600), appearance: .darkAqua), to: directory.appending(path: "clean-mode.png"))
        }
        // What is said below the status item while the panel is closed.
        if wanted("toasts") {
            let said = [Headline(title: "Sound is muted.", detail: "Studio Headphones"), Headline(title: "Safari has the machine.", detail: "3 slowed, 1 frozen."),
                        Headline(title: "Capture in 4 s.", detail: "Open what should be in it.", offer: .init("Cancel") {}),
                        Headline(title: "No text in that frame.", detail: "Nothing was copied.", isAlert: true),
                        Headline(title: "Field Drive is still in use.", detail: "Preview has files open there.", isAlert: true, offer: .init("Quit Preview") {}),
                        Headline(title: "npm run build is done.", detail: "After 12 min. This Mac may sleep again."),
                        Headline(title: "Fans need root access.", detail: "The boost is on, the fans stay with macOS.", isAlert: true, offer: .init("Unlock root access") {})]
            let sheet = VStack(spacing: 14) { ForEach(said.indices, id: \.self) { ToastView(headline: said[$0]) {} } }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.gray)
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                write(render(sheet, size: CGSize(width: 520, height: 560), appearance: appearance), to: directory.appending(path: "toasts-\(appearance == .darkAqua ? "dark" : "light").png"))
            }
        }
        // The arrow keys on a control: a slider of a display, and a switch in the list of modules.
        if wanted("keys") {
            let displays = shell([ProcessesPreview.scenes[0].manifest, DisplaysPreview.scenes[0].manifest])
            displays.open(DisplaysPreview.scenes[0].manifest.id)
            write(render(PanelView(shell: displays), size: Theme.panelSize, appearance: .darkAqua) {
                (0..<2).forEach { _ in displays.keys.move(.down) }
            }, to: directory.appending(path: "keys-slider-dark.png"))
            let modules = shell([ProcessesPreview.scenes[0].manifest, DisplaysPreview.scenes[0].manifest, TelemetryPreview.scenes[0].manifest])
            modules.toggleModules()
            write(render(PanelView(shell: modules), size: Theme.panelSize, appearance: .aqua) {
                (0..<5).forEach { _ in modules.keys.move(.down) }
            }, to: directory.appending(path: "keys-switch-light.png"))
        }
        if wanted("speed-sheet") {
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                write(render(RadarPreview.speedSheet(), size: CGSize(width: 380, height: 900), appearance: appearance),
                      to: directory.appending(path: "speed-sheet-\(appearance == .darkAqua ? "dark" : "light").png"))
            }
        }
        if wanted("typing") {
            for (index, look) in CapturePreview.looks.enumerated() {
                for isDrawn in [false, true] {
                    guard let view = CapturePreview.typing(look, isDrawn: isDrawn) else { continue }
                    write(render(view, size: CGSize(width: 450, height: 120), appearance: .aqua), to: directory.appending(path: "typing-\(index)-\(isDrawn ? "drawn" : "field").png"))
                }
            }
        }
        if wanted("specimen"), let specimen = CapturePreview.specimen() {
            write(NSBitmapImageRep(cgImage: specimen), to: directory.appending(path: "specimen.png"))
        }
        if wanted("grounds"), let grounds = CapturePreview.grounds() {
            write(NSBitmapImageRep(cgImage: grounds), to: directory.appending(path: "grounds.png"))
        }
        if wanted("strip") {
            for isDark in [true, false] {
                write(render(StripSample(isDark: isDark), size: CGSize(width: 560, height: 24), appearance: isDark ? .darkAqua : .aqua),
                      to: directory.appending(path: "strip-\(isDark ? "dark" : "light").png"))
            }
        }
        if wanted("menubar") {
            write(render(MenuBarSample(), size: CGSize(width: 150, height: 24), appearance: .aqua), to: directory.appending(path: "menubar.png"))
        }
        // Two short films for the README: one program is shown out, and then the rest of the suite.
        if wanted("demo") { writeGIF(kick, to: directory.appending(path: "demo.gif")) }
        if wanted("tour") {
            let stops = ["apps", "telemetry", "displays-mixed", "windows-places", "sound", "battery", "fans-own", "boost-on", "capture", "radar-picked", "lockdown", "storage", "tools-active"]
            writeGIF(stops.compactMap { stop in scenes.first { $0.0 == stop } }.map { (still($0.1), 1.6) }, to: directory.appending(path: "tour.gif"))
        }
        guard only == nil else { return true }
        write(render(AppIcon(), size: CGSize(width: 512, height: 512), appearance: .darkAqua), to: directory.appending(path: "icon.png"))
        return true
    }

    /// The panel for a picture, in which every other module is there to lead to.
    private static func panel(of shell: ShellModel) -> PanelView {
        shell.host.onWay = { _, _ in {} }
        return PanelView(shell: shell)
    }

    /// The panel as somebody has it who uses everything: one module with fixed content, open, and
    /// every other one in the dock with nothing behind it.
    private static func suite(around staged: ModuleManifest, root: RootAccess.State = .off) -> ShellModel {
        let shell = shell(Roster.modules.map { $0.id == staged.id ? staged : hollow($0) }, root: root)
        shell.open(staged.id)
        return shell
    }

    /// A module by its real name, symbol and summary, with nothing behind it.
    private static func hollow(_ real: ModuleManifest) -> ModuleManifest {
        ModuleManifest(id: real.id, title: real.title, symbol: real.symbol, summary: real.summary, placement: real.placement) { _ in StandIn(title: real.title, chips: []) }
    }

    /// One frame of a film.
    private static func still(_ shell: ShellModel, pointer: Pointer? = nil) -> NSBitmapImageRep? {
        render(Backdrop(panel: panel(of: shell), pointer: pointer), size: Backdrop.size, appearance: .darkAqua)
    }

    /// Tick, quit, block: the pointer travels to what is pressed next, and presses it. Where that is
    /// follows from the layout of the panel, so a change there asks for a look at the film.
    private static var kick: [(NSBitmapImageRep?, Double)] {
        let presses = [CGPoint(x: 448, y: 273), CGPoint(x: 435, y: 583), CGPoint(x: 214, y: 641),
                       CGPoint(x: 448, y: 273), CGPoint(x: 448, y: 423), CGPoint(x: 391, y: 583), CGPoint(x: 361, y: 641)]
        var pointer = CGPoint(x: 300, y: 480)
        var frames: [(NSBitmapImageRep?, Double)] = []
        for (index, frame) in ProcessesPreview.film.enumerated() {
            let shell = suite(around: frame.scene.manifest, root: frame.scene.root)
            frames.append((still(shell, pointer: Pointer(at: pointer)), frame.seconds))
            guard presses.indices.contains(index), index + 1 < ProcessesPreview.film.count else { continue }
            let start = pointer, end = presses[index], steps = 6
            for step in 1...steps {
                let way = Double(step) / Double(steps), eased = way * way * (3 - 2 * way)
                pointer = CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased)
                frames.append((still(shell, pointer: Pointer(at: pointer)), 0.05))
            }
            frames.append((still(shell, pointer: Pointer(at: pointer, isPressed: true)), 0.18))
        }
        return frames
    }

    /// A shell around fixed modules, opened the way the panel opens it.
    static func shell(_ manifests: [ModuleManifest], root: RootAccess.State = .off) -> ShellModel {
        let host = ModuleHost(root: root), pulse = Pulse()
        // A picture looks the same however long the ones before it took.
        pulse.isResting = true
        // A folder of its own for every shell: none of them reads what another one left behind.
        let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-preview-\(getpid())-\(UUID().uuidString)")
        let registry = Registry(manifests: manifests, defaults: manifests.map(\.id), host: host, pulse: pulse, directory: directory)
        let shell = ShellModel(registry: registry, host: host, pulse: pulse, directory: directory, userName: "jexnator")
        host.shortcuts.offer(ShellModel.paletteShortcut, "Open the palette", group: ShellModel.name) {}
        shell.panelDidOpen()
        return shell
    }

    /// States of the shell itself. The ones named `check-` show how it copes with modules that
    /// do not exist yet; they are for the eye of whoever changes the shell, not for the README.
    private static var shellScenes: [(String, ShellModel)] {
        let processes = ProcessesPreview.scenes[0].manifest
        let planned: [(String, String)] = [
            ("Telemetry", "waveform.path.ecg"), ("Displays", "sun.max"), ("Battery", "battery.75percent"), ("Fans", "fanblades"),
            ("Boost", "bolt"), ("Capture", "camera.viewfinder"), ("Radar", "dot.radiowaves.left.and.right"), ("Cleaner", "trash"),
            ("Lockdown", "lock.shield"), ("Tools", "wrench.and.screwdriver"),
        ]
        func standIn(_ entry: (String, String), chips: [String] = [], availability: Availability = .ready) -> ModuleManifest {
            ModuleManifest(id: ModuleID(rawValue: entry.0.lowercased()), title: entry.0, symbol: entry.1, summary: "Not built yet", probe: { availability }) { _ in
                StandIn(title: entry.0, chips: chips)
            }
        }

        let modules = shell([processes], root: .on)
        modules.toggleModules()
        func palette(_ typed: String, _ others: [ModuleManifest] = []) -> ShellModel {
            let shell = shell([processes, LauncherPreview.manifest] + others)
            shell.togglePalette()
            shell.text = typed
            return shell
        }

        let dock = shell([processes, standIn(planned[1]), standIn(planned[9])])
        let full = shell([processes] + planned.map { standIn($0) })
        full.open("displays")
        let chips = shell([processes, standIn(planned[9], chips: ["Awake 42 min", "Microphone stays muted"])])
        let manyChips = shell([processes, standIn(planned[9], chips: ["Awake 42 min", "Microphone stays muted", "Clean mode", "Boost", "Dimmed to 40 %"])])
        let sheet = shell([processes, standIn(planned[1], chips: ["Awake 42 min"]), standIn(planned[3], availability: .unavailable("This Mac has no fans.")),
                           standIn(planned[5], availability: .limited("Needs Screen Recording"))])
        sheet.setEnabled("fans", true)
        sheet.toggleModules()
        let nothing = shell([processes])
        nothing.setEnabled(processes.id, false)
        // How the dock and the list of modules hold every module the app ships.
        let everything = Roster.modules.map(hollow)
        let roster = shell(everything)
        roster.open("displays")
        let rosterList = shell(everything)
        rosterList.toggleModules()
        // The same list with everything off but the first: each row says what switching it on gets you.
        let rosterOff = shell(everything)
        for manifest in everything.dropFirst() { rosterOff.setEnabled(manifest.id, false) }
        rosterOff.toggleModules()
        // The very first start, as it really is: what is on by itself, and all there is to choose from.
        let first = shell(everything)
        for manifest in everything where !Roster.defaults.contains(manifest.id) { first.setEnabled(manifest.id, false) }
        first.welcome()
        // Every shortcut the modules offer, as the list of shortcuts holds them.
        let keys = shell([processes, CaptureModule.manifest, WindowsModule.manifest, SoundModule.manifest])
        keys.openShortcuts()
        // The pointer on a button of the composer, which then says what it does.
        let pointing = shell([processes])
        pointing.pointed = "processes.block"
        // The module with the most areas next to the rail, where its tabs have the least room.
        let tabs = shell([processes, standIn(planned[0])])
        return [("check-tabs", tabs), ("check-pointing", pointing), ("modules", modules), ("palette", palette("sy")), ("palette-all", palette("", [ToolsPreview.scenes[0].manifest])),
                ("palette-sum", palette("1250 + 7.7%")), ("palette-complete", palette("cal")), ("palette-verb", palette("quit hu")), ("palette-none", palette("zzz")),
                ("check-dock", dock), ("check-dock-full", full), ("check-roster", roster), ("check-roster-modules", rosterList), ("check-roster-off", rosterOff), ("welcome", first), ("check-shortcuts", keys),
                ("check-chips", chips), ("check-chips-many", manyChips), ("check-modules", sheet), ("check-nothing-on", nothing)]
    }

    /// Hosts the view in an off-screen window and draws it into a bitmap with two pixels per point,
    /// whatever display the build machine has.
    /// - Parameter settled: Runs once the view is on screen, for what can only be done then.
    static func render(_ view: some View, size: CGSize, appearance: NSAppearance.Name, settled: (() -> Void)? = nil) -> NSBitmapImageRep? {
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
        if let settled {
            settled()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        // A list that was just scrolled shows its scroller for a moment, and in no picture.
        for list in host.lists { list.hasVerticalScroller = false }
        host.layoutSubtreeIfNeeded()
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        bitmap?.size = size
        if let bitmap { host.cacheDisplay(in: host.bounds, to: bitmap) }
        window.orderOut(nil)
        return bitmap
    }

    static func write(_ bitmap: NSBitmapImageRep?, to url: URL) {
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

}

/// Stands in for a module that does not exist yet.
@MainActor
@Observable
private final class StandIn: ForcequitterModule {
    private let title: String
    private var chips: [String]

    init(title: String, chips: [String]) {
        self.title = title
        self.chips = chips
    }

    func start() {}

    var headline: Headline { Headline(title: "\(title) goes here.") }

    var states: [ActiveState] {
        chips.map { chip in
            ActiveState(id: chip, symbol: "cup.and.saucer.fill", title: chip) { [weak self] in self?.chips.removeAll { $0 == chip } }
        }
    }

    func view() -> AnyView {
        AnyView(EmptyState(""))
    }
}

/// The panel on an opaque stage. A GIF has no soft transparency, so the rounded corners need a background.
private struct Backdrop: View {
    static let size = CGSize(width: Theme.panelSize.width + 56, height: Theme.panelSize.height + 56)
    let panel: PanelView
    var pointer: Pointer?

    var body: some View {
        panel
            .frame(width: Theme.panelSize.width, height: Theme.panelSize.height)
            .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(LinearGradient(colors: [Color(dark: 0x35214F, light: 0x35214F), Color(dark: 0x141414, light: 0x141414)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(alignment: .topLeading) { pointer }
    }
}

/// The pointer in a film, with a ring around its tip while it presses.
private struct Pointer: View {
    let at: CGPoint
    var isPressed = false

    var body: some View {
        let cursor = NSCursor.arrow
        ZStack(alignment: .topLeading) {
            if isPressed {
                Circle().stroke(.white.opacity(0.7), lineWidth: 2).frame(width: 30, height: 30).offset(x: at.x - 15, y: at.y - 15)
            }
            Image(nsImage: cursor.image).offset(x: at.x - cursor.hotSpot.x, y: at.y - cursor.hotSpot.y)
        }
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

/// The readings in the menu bar the way they sit there, one of them out of the ordinary: with
/// something active, and with the panel open.
private struct StripSample: View {
    let isDark: Bool

    private static let indicators = [
        Indicator(id: "processor", text: "34%", gauge: .bars([0.5, 0.3, 0.7, 0.9, 0.45, 0.2, 0.6, 0.35, 0.15, 0.25], isMinor: [true, true] + [Bool](repeating: false, count: 8))),
        Indicator(id: "memory", text: "17.5G", gauge: .ring(0.55)),
        Indicator(id: "heat", text: "91°", gauge: .column(0.87), isAlert: true),
        Indicator(id: "network", text: "↓1.2M", gauge: .trace([0.1, 0.12, 0.3, 0.9, 0.5, 0.2, 0.15, 0.4, 0.8, 1, 0.6, 0.3, 0.2, 0.45, 0.7, 0.5])),
    ]

    var body: some View {
        // The very picture the status item is given: the readings and the mark as one.
        HStack(spacing: 14) {
            if let strip = StatusStrip.image(Self.indicators, isDark: isDark, scale: 2) {
                Image(nsImage: StatusStrip.joined(strip, with: Mark.statusImage(lit: false, busyOnDark: isDark), isDark: isDark, scale: 2))
                Image(nsImage: StatusStrip.joined(strip, with: Mark.statusImage(lit: true), isDark: isDark, scale: 2))
            }
        }
        .frame(width: 560, height: 24)
        .background(isDark ? Color(white: 0.16) : Color(white: 0.92))
    }
}

/// The status item at its real size, to judge it at 18 points: idle, with something active, and lit.
private struct MenuBarSample: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(nsImage: Mark.statusImage(lit: false))
            Image(nsImage: Mark.statusImage(lit: false, busyOnDark: false))
            Image(nsImage: Mark.statusImage(lit: true))
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
        }
        .foregroundStyle(.black)
        .frame(width: 150, height: 24)
        .background(Color(white: 0.92))
    }
}
#endif
