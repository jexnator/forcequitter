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

/// State and behaviour behind Capture. The module keeps no picture in memory: every capture goes
/// to a file at once, and the list shows small previews of the newest ones.
@MainActor
@Observable
public final class CaptureModel {
    enum Mode: Sendable {
        /// A frame the user drags.
        case area
        /// The window the user clicks.
        case window
        /// The display under the pointer.
        case screen
        /// The text inside a frame, read and copied instead of saved.
        case text
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World {
        var shooter: any Shooting = ScreenShooter()
        var folder = Export.folder
        var now: @MainActor () -> Date = { Date() }
        /// Lets the user choose with the pointer; nil if they backed out.
        var pick: @MainActor (Picker.Mode, [WindowInfo]) async -> Target? = { await Picker.pick($0, among: $1) }
        var screenUnderPointer: @MainActor () -> CGDirectDisplayID = { Picker.screenUnderPointer() }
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
        /// Opens the editor on a capture.
        var edit: @MainActor (URL, _ onSave: @escaping @MainActor () -> Void) -> Void = { Editor.open($0, onSave: $1) }
        /// Pins a capture on screen. Returns how to take it down, or nil if the file is gone.
        var pin: @MainActor (URL, _ onClose: @escaping @MainActor () -> Void) -> (@MainActor () -> Void)? = { Pin.show($0, onClose: $1) }
    }

    private(set) var recent: [CaptureItem] = []
    private(set) var isBusy = false
    /// How many captures are pinned on screen.
    private(set) var pinned = 0
    /// The result of the last action, shown for a moment.
    private(set) var notice: Headline?

    @ObservationIgnored private let world: World
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private var noticeEnd: Hold?
    @ObservationIgnored private var pins: [URL: (hold: Hold, close: @MainActor () -> Void)] = [:]
    @ObservationIgnored private var countdown: Hold?

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World())
    }

    init(context: ModuleContext, world: World) {
        self.context = context
        self.world = world
    }

    // MARK: Lifecycle

    public func start() {}

    public func attention(_ isOnScreen: Bool) {
        guard isOnScreen else {
            noticeEnd?.release()
            return notice = nil
        }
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
        if mode == .screen, seconds > 0 {
            countdown?.release()
            countdown = context.after(Double(seconds)) { [weak self] in self?.shoot(.screen) }
            return
        }
        isBusy = true
        Task {
            defer { isBusy = false }
            guard let target = await target(for: mode) else { return }
            guard let shot = await world.shooter.capture(target) else {
                return announce(Headline(title: "macOS did not hand over the picture.", detail: "Check Screen Recording under Privacy & Security.", isAlert: true))
            }
            if mode == .text { await read(shot) } else { keep(shot) }
        }
    }

    private func target(for mode: Mode) async -> Target? {
        switch mode {
        case .screen: .display(world.screenUnderPointer())
        case .area, .text: await world.pick(.area, [])
        case .window: await world.pick(.window, await world.shooter.windows())
        }
    }

    /// Saves the capture, puts it on the clipboard and says so in the menu bar.
    private func keep(_ shot: Shot) {
        do {
            let url = try Export.save(shot.image, scale: shot.scale, to: world.folder, at: world.now())
            if let data = try? Data(contentsOf: url) { world.copyImage(data) }
            context.host.flash()
            context.host.acknowledge()
            look()
        } catch {
            announce(Headline(title: "The capture could not be saved.", detail: world.folder.path, isAlert: true))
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
        world.edit(item.url) { [weak self] in self?.look() }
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
