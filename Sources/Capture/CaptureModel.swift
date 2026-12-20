import AppKit
import CaptureCore
import ForcequitterKit
import ModuleKit
import Observation

/// A capture on disk, with a small preview of it.
struct CaptureItem: Identifiable, Equatable {
    let url: URL
    let preview: CGImage?

    var id: String { url.path }

    static func == (lhs: CaptureItem, rhs: CaptureItem) -> Bool {
        lhs.url == rhs.url && (lhs.preview == nil) == (rhs.preview == nil)
    }
}

/// A display that can be captured, as the list shows it.
struct DisplayChoice: Identifiable, Equatable, Sendable {
    let id: CGDirectDisplayID
    let name: String
}

/// State and behaviour behind Capture. The module keeps no picture in memory: what is captured
/// is worked on right where it was taken, and what is kept goes to a file at once.
@MainActor
@Observable
public final class CaptureModel {
    enum Mode: Equatable, Sendable {
        /// A frame the user drags, or a window they click.
        case pick
        /// The display under the pointer.
        case screen
        /// One display in particular.
        case display(CGDirectDisplayID)
        /// Every display, each into a file of its own, with nothing to choose or draw.
        case everything
        /// The text inside a frame, read and copied instead of saved.
        case text
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World {
        var shooter: any Shooting = ScreenShooter()
        var folder = Export.folder
        var now: @MainActor () -> Date = { Date() }
        var displays: @MainActor () -> [DisplayChoice] = { NSScreen.screens.map { DisplayChoice(id: $0.displayID, name: $0.localizedName) } }
        var displayUnderPointer: @MainActor () -> CGDirectDisplayID = { Stage.displayUnderPointer() }
        /// Shows the frozen displays and lets the user choose and draw. Nil if they backed out.
        /// - Parameter isQuick: The choice is the answer; there is nothing to draw.
        var stage: @MainActor (_ frozen: [Frozen], _ start: Stage.Start, _ windows: [WindowInfo], _ isQuick: Bool) async -> Stage.Outcome? = {
            await Stage.run($0, start: $1, windows: $2, isQuick: $3)
        }
        /// Opens the editor on a capture that is already a file.
        var edit: @MainActor (URL) async -> Stage.Outcome? = { await Editor.edit($0) }
        var read: @Sendable (CGImage) async -> [String] = { await TextReader.read($0) }
        var copyImage: @MainActor (Data) -> Void = { data in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(data, forType: .png)
        }
        var copyText: @MainActor (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        var reveal: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
        var trash: @MainActor (URL) -> Bool = { (try? FileManager.default.trashItem(at: $0, resultingItemURL: nil)) != nil }
        /// Pins a capture on screen. Returns how to take it down, or nil if the file is gone.
        var pin: @MainActor (URL, _ onClose: @escaping @MainActor () -> Void) -> (@MainActor () -> Void)? = { Pin.show($0, onClose: $1) }
    }

    private(set) var recent: [CaptureItem] = []
    private(set) var displays: [DisplayChoice] = []
    private(set) var isBusy = false
    /// How many captures are pinned on screen.
    private(set) var pinned = 0
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private var pins: [URL: (hold: Hold, close: @MainActor () -> Void)] = [:]
    @ObservationIgnored private var countdown: Hold?

    /// The shortcuts that start a capture from any app, without a detour through the panel. One
    /// key for all of them, the A, and one more modifier for each other kind: easy to keep in the
    /// hand. The user can give each one other keys in the list of shortcuts.
    static let shortcuts: [(mode: Mode, id: String, title: String, fallback: Shortcut)] = [
        (.pick, "capture.pick", "Capture area or window", .shiftCommand(0, "A")),
        (.screen, "capture.screen", "Capture this display", .shiftCommand(0, "A", control: true)),
        (.text, "capture.text", "Copy text from screen", .shiftCommand(0, "A", option: true)),
    ]

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World(), isLive: true)
    }

    init(context: ModuleContext, world: World, isLive: Bool = false) {
        self.context = context
        self.world = world
        self.isLive = isLive
    }

    // MARK: Lifecycle

    /// Offers the shortcuts. They cost nothing until one is pressed.
    public func start() {
        for shortcut in Self.shortcuts {
            context.shortcut(shortcut.id, shortcut.title, fallback: shortcut.fallback) { [weak self] in self?.shoot(shortcut.mode) }
        }
    }

    /// Brings up the list of all shortcuts.
    func showShortcuts() {
        context.host.showShortcuts()
    }

    /// The keys that start a kind of capture right now, as they are written; nil if it has none.
    func keys(for mode: Mode) -> String? {
        Self.shortcuts.first { $0.mode == mode }.flatMap { context.host.shortcuts.label($0.id) }
    }

    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            noticeEnd?.release()
            return notice = nil
        }
        displays = world.displays()
        look()
    }

    public func stop() {
        countdown?.release()
        unpinAll()
    }

    // MARK: Capturing

    var isAllowed: Bool { world.shooter.isAllowed }

    /// Takes a capture. The panel gets out of the way first.
    /// - Parameter seconds: Waits that long before a capture of the screen, to get a menu or a
    ///   hover state into the picture.
    func shoot(_ mode: Mode, after seconds: Int = 0) {
        guard !isBusy else { return }
        guard world.shooter.isAllowed else {
            world.shooter.askForAccess()
            return show(Headline(title: "Capture needs Screen Recording.", detail: "Allow Forcequitter under Privacy & Security, then start it again.", isAlert: true))
        }
        context.host.dismiss()
        if seconds > 0 {
            countdown?.release()
            countdown = context.after(Double(seconds)) { [weak self] in self?.shoot(mode) }
            return
        }
        isBusy = true
        Task {
            defer { isBusy = false }
            // Every display is frozen in the same moment, before anything of ours is on screen.
            let frozen = await freeze()
            guard !frozen.isEmpty else {
                return announce(Headline(title: "macOS did not hand over the picture.", detail: "Check Screen Recording under Privacy & Security.", isAlert: true))
            }
            switch mode {
            case .everything:
                frozen.forEach { keep($0.shot) }
            case .pick, .text:
                await take(world.stage(frozen, .pick, await world.shooter.windows(), mode == .text))
            case .screen:
                await take(world.stage(frozen, .display(world.displayUnderPointer()), [], false))
            case .display(let id):
                await take(world.stage(frozen, .display(id), [], false))
            }
        }
    }

    private func freeze() async -> [Frozen] {
        let shooter = world.shooter
        return await withTaskGroup(of: Frozen?.self) { group in
            for display in world.displays() {
                group.addTask { await shooter.capture(.display(display.id)).map { Frozen(display: display.id, shot: $0) } }
            }
            var frozen: [Frozen] = []
            for await one in group { if let one { frozen.append(one) } }
            return frozen
        }
    }

    /// Does what the user decided on the stage or in the editor.
    private func take(_ outcome: Stage.Outcome?) async {
        switch outcome {
        case nil:
            break
        case .copy(let shot):
            guard let data = Export.png(shot.image, scale: shot.scale) else { return }
            world.copyImage(data)
            context.host.flash()
            context.host.acknowledge()
        case .save(let shot):
            keep(shot, copies: false)
        case .pin(let shot):
            if let url = keep(shot, copies: false) { togglePin(CaptureItem(url: url, preview: nil)) }
        case .read(let shot):
            await read(shot)
        }
    }

    /// Saves the capture and says so in the menu bar.
    /// - Parameter copies: Also puts it on the clipboard.
    @discardableResult
    private func keep(_ shot: Shot, copies: Bool = true) -> URL? {
        do {
            let url = try Export.save(shot.image, scale: shot.scale, to: world.folder, at: world.now())
            if copies, let data = try? Data(contentsOf: url) { world.copyImage(data) }
            context.host.flash()
            context.host.acknowledge()
            look()
            return url
        } catch {
            announce(Headline(title: "The capture could not be saved.", detail: world.folder.path, isAlert: true))
            return nil
        }
    }

    private func read(_ shot: Shot) async {
        let lines = await world.read(shot.image)
        guard !lines.isEmpty else {
            return announce(Headline(title: "No text in that frame.", detail: "Nothing was copied.", isAlert: true))
        }
        world.copyText(lines.joined(separator: "\n"))
        context.host.flash()
        announce(Headline(title: lines.count == 1 ? "1 line copied." : "\(lines.count) lines copied.", detail: lines[0]))
    }

    // MARK: Recent captures

    func copy(_ item: CaptureItem) {
        guard let data = try? Data(contentsOf: item.url) else { return gone(item) }
        world.copyImage(data)
        show(Headline(title: "Copied.", detail: item.url.lastPathComponent))
    }

    func edit(_ item: CaptureItem) {
        context.host.dismiss()
        Task { await take(world.edit(item.url)) }
    }

    func reveal(_ item: CaptureItem) {
        world.reveal(item.url)
    }

    func trash(_ item: CaptureItem) {
        unpin(item.url)
        guard world.trash(item.url) else { return gone(item) }
        look()
    }

    func isPinned(_ item: CaptureItem) -> Bool {
        pins[item.url] != nil
    }

    /// Puts a capture on screen above everything else, or takes it down again.
    func togglePin(_ item: CaptureItem) {
        if pins[item.url] != nil { return unpin(item.url) }
        let url = item.url
        guard let close = world.pin(url, { [weak self] in self?.unpin(url, isClosed: true) }) else { return gone(item) }
        // A pinned picture is a window that stays: it is entered like everything else that lingers.
        pins[url] = (context.hold("Keeps a capture pinned on screen") {}, close)
        pinned = pins.count
    }

    func unpinAll() {
        pins.keys.forEach { unpin($0) }
    }

    private func unpin(_ url: URL, isClosed: Bool = false) {
        guard let pin = pins.removeValue(forKey: url) else { return }
        if !isClosed { pin.close() }
        pin.hold.release()
        pinned = pins.count
    }

    private func gone(_ item: CaptureItem) {
        show(Headline(title: "That capture is gone.", detail: "The file was moved or deleted.", isAlert: true))
        look()
    }

    /// Reads the newest captures from the folder, with previews decoded at their small size.
    private func look() {
        let folder = world.folder
        Task { [weak self] in
            let items = await background {
                Export.recent(in: folder, limit: 8).map { Loaded(url: $0, preview: Export.thumbnail(of: $0, side: 120)) }
            }
            self?.recent = items.map { CaptureItem(url: $0.url, preview: $0.preview) }
        }
    }

    /// Carries a preview across threads. A decoded image is never changed again.
    private struct Loaded: @unchecked Sendable {
        let url: URL
        let preview: CGImage?
    }

    // MARK: Internals

    /// Says something although the panel is closed: in the header, the next time it opens.
    private func announce(_ headline: Headline) {
        show(headline)
        context.host.flash()
    }

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeEnd?.release()
        noticeEnd = context.after(notice.isAlert ? 30 : 12) { [weak self] in self?.notice = nil }
    }
}
