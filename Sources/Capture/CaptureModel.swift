import AppKit
import CaptureCore
import ForcequitterKit
import ModuleKit
import Observation

/// A capture or a recording on disk: what it is, and a small picture of it once that was made.
struct CaptureItem: Identifiable, Equatable, @unchecked Sendable {
    let url: URL
    var facts: Export.Facts?
    /// Never changed again once it is there, so it may cross threads.
    var preview: CGImage?

    var id: String { url.path }
    var isMovie: Bool { url.pathExtension == "mp4" }

    static func == (lhs: CaptureItem, rhs: CaptureItem) -> Bool {
        lhs.url == rhs.url && lhs.facts == rhs.facts && (lhs.preview == nil) == (rhs.preview == nil)
    }
}

/// A display that can be captured, and where it stands on the desk.
struct DisplayChoice: Identifiable, Equatable, Sendable {
    let id: CGDirectDisplayID
    let name: String
    var frame = CGRect.zero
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

    enum Area: String, CaseIterable {
        case picture, video

        var title: String {
            self == .picture ? "Picture" : "Video"
        }
    }

    /// What a recording is of.
    enum Reel: Equatable, Sendable {
        /// The display under the pointer.
        case screen
        case display(CGDirectDisplayID)
        /// Every display, each into a file of its own, started together.
        case everything
        /// A frame the user draws.
        case area
    }

    struct Settings: Codable, Equatable {
        /// What the Mac plays goes into a recording.
        var recordsSound = false
        /// The folder the last capture was saved to by hand: the next one is offered the same.
        var lastFolder: String?
        /// Captures saved by hand, newest first: wherever they went and whatever they are called,
        /// the list of the latest shows them.
        var saved: [String] = []

        init() {}

        /// Settings an earlier version saved lack what came later, which takes its default then.
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            recordsSound = try values.decodeIfPresent(Bool.self, forKey: .recordsSound) ?? false
            lastFolder = try values.decodeIfPresent(String.self, forKey: .lastFolder)
            saved = try values.decodeIfPresent([String].self, forKey: .saved) ?? []
        }
    }

    /// Everything the module touches outside of the app. Replaced in previews and tests.
    struct World {
        var shooter: any Shooting = ScreenShooter()
        var recorder: any Recording = ScreenRecorder()
        var play: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
        var folder = Export.folder
        var now: @MainActor () -> Date = { Date() }
        var displays: @MainActor () -> [DisplayChoice] = {
            NSScreen.screens.map { DisplayChoice(id: $0.displayID, name: $0.localizedName, frame: CGDisplayBounds($0.displayID)) }
        }
        var displayUnderPointer: @MainActor () -> CGDirectDisplayID = { Stage.displayUnderPointer() }
        /// Shows the frozen displays and lets the user choose and draw. Nil if they backed out.
        var stage: @MainActor (_ frozen: [Frozen], _ start: Stage.Start, _ windows: [WindowInfo], _ use: Stage.Use) async -> Stage.Outcome? = {
            await Stage.run($0, start: $1, windows: $2, use: $3)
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
        var copyFile: @MainActor (URL) -> Void = { url in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
        }
        var reveal: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
        /// Length of a recording and a picture out of it.
        var reel: @Sendable (URL) async -> (seconds: TimeInterval, poster: CGImage?)? = { await Export.reel(of: $0, side: CaptureModel.previewSide) }
        var openSettings: @MainActor () -> Void = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
        }
        /// Asks under which name and where a capture is saved, with a name and a folder
        /// filled in. Nil if the user backed out.
        var ask: @MainActor (_ name: String, _ folder: URL) -> URL? = { name, folder in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = name
            panel.directoryURL = folder
            panel.canCreateDirectories = true
            panel.prompt = "Save"
            panel.message = "Name the capture and choose where it goes. The folder is remembered."
            NSApp.activate(ignoringOtherApps: true)
            return panel.runModal() == .OK ? panel.url : nil
        }
        /// Shows what became of a capture in the corner of the display. Returns what takes it away.
        var slip: @MainActor (Slip) -> @MainActor () -> Void = { SlipWindow.show($0) }
        /// How long a slip stands: long enough to read it and to reach its button.
        var slipSeconds: TimeInterval = 6
        var trash: @MainActor (URL) -> Bool = { (try? FileManager.default.trashItem(at: $0, resultingItemURL: nil)) != nil }
        /// Pins a capture on screen. Returns how to take it down, or nil if the file is gone.
        var pin: @MainActor (URL, _ onClose: @escaping @MainActor () -> Void) -> (@MainActor () -> Void)? = { Pin.show($0, onClose: $1) }
    }

    var area = Area.picture
    private(set) var recent: [CaptureItem] = []
    /// The newest recordings.
    private(set) var movies: [CaptureItem] = []
    /// The capture or recording whose menu is unfolded under it.
    var unfolded: URL?
    private(set) var settings: Settings
    /// Since when the screen is being recorded; nil while it is not.
    private(set) var recordingSince: Date?
    /// How long the recording runs, counted once a second.
    private(set) var elapsed: TimeInterval = 0
    /// What is being recorded, in words.
    private(set) var subject = ""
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
    /// The slip in the corner, for as long as it stands there.
    @ObservationIgnored private var slip: Hold?
    @ObservationIgnored private var pins: [URL: (hold: Hold, close: @MainActor () -> Void)] = [:]
    @ObservationIgnored private var countdown: Hold?
    @ObservationIgnored private var isOnScreen = false
    /// Counts the looks at the files, so that a slow one does not undo what a later one found.
    @ObservationIgnored private var looks = 0
    @ObservationIgnored private let preferences: Store<Settings>
    @ObservationIgnored private var tapes: [(tape: any Tape, url: URL)] = []
    @ObservationIgnored private var reelHold: Hold?
    @ObservationIgnored private var reelClock: Hold?

    /// The shortcuts that start a capture from any app, without a detour through the panel. One
    /// key for all of them, the A, and one more modifier for each other kind: easy to keep in the
    /// hand. The user can give each one other keys in the list of shortcuts.
    static let shortcuts: [(mode: Mode, id: String, title: String, symbol: String, fallback: Shortcut)] = [
        (.pick, "capture.pick", "Capture area or window", "viewfinder", .shiftCommand(0, "A")),
        (.screen, "capture.screen", "Capture this display", "display", .shiftCommand(0, "A", control: true)),
        (.text, "capture.text", "Copy text from screen", "text.viewfinder", .shiftCommand(0, "A", option: true)),
    ]

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World(), isLive: true)
    }

    init(context: ModuleContext, world: World, isLive: Bool = false) {
        self.context = context
        self.world = world
        self.isLive = isLive
        preferences = Store(file: context.directory.appending(path: "capture.json"))
        settings = preferences.load() ?? Settings()
    }

    // MARK: Lifecycle

    /// Offers the shortcuts. They cost nothing until one is pressed.
    public func start() {
        for shortcut in Self.shortcuts {
            context.shortcut(shortcut.id, shortcut.title, icon: .symbol(shortcut.symbol), fallback: shortcut.fallback) { [weak self] in self?.shoot(shortcut.mode) }
        }
        // The same key with every modifier: one press starts a recording, the next one ends it.
        context.shortcut(Self.recordShortcut, "Start or stop recording", icon: .symbol("record.circle"), fallback: .shiftCommand(0, "A", control: true, option: true)) { [weak self] in
            self?.toggleRecording()
        }
    }

    static let recordShortcut = "capture.record"

    /// The keys that start and end a recording right now, as they are written.
    var recordKeys: String? {
        context.host.shortcuts.label(Self.recordShortcut)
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
        self.isOnScreen = isOnScreen
        guard isOnScreen else {
            noticeEnd?.release()
            return notice = nil
        }
        displays = world.displays()
        tick()
        look()
    }

    public func stop() {
        countdown?.release()
        unpinAll()
    }

    // MARK: Capturing

    var isAllowed: Bool { world.shooter.isAllowed }

    /// The way to the one switch. Asking puts the app on the list there; the first time macOS
    /// also shows a dialog of its own.
    func askForAccess() {
        world.shooter.askForAccess()
        world.openSettings()
    }

    /// Whether macOS hands out the picture. Says so if it does not.
    private func mayLook(for what: String) -> Bool {
        guard !isAllowed else { return true }
        // Puts the app on the list in System Settings, where the switch is.
        world.shooter.askForAccess()
        announce(Headline(title: "\(what) needs Screen Recording.", detail: "macOS hands out the picture only with your yes.", isAlert: true,
                          offer: .init("Open settings") { [world] in world.openSettings() }))
        return false
    }

    /// Takes a capture. The panel gets out of the way first.
    /// - Parameter seconds: Waits that long before a capture of the screen, to get a menu or a
    ///   hover state into the picture.
    func shoot(_ mode: Mode, after seconds: Int = 0) {
        guard !isBusy, mayLook(for: "Capture") else { return }
        context.host.dismiss()
        countdown?.release()
        guard seconds == 0 else { return count(down: seconds, to: mode) }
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
                let kept = frozen.compactMap { keep($0.shot) }
                guard let first = kept.first else { return }
                announce(Headline(title: kept.count == 1 ? "1 capture saved." : "\(kept.count) captures saved.", detail: "One per display, in \(world.folder.lastPathComponent).",
                                  offer: .init("Show") { [world] in world.reveal(first) }))
            case .pick, .text:
                await take(world.stage(frozen, .pick, await world.shooter.windows(), mode == .text ? .read : .edit))
            case .screen:
                await take(world.stage(frozen, .display(world.displayUnderPointer()), [], .edit))
            case .display(let id):
                await take(world.stage(frozen, .display(id), [], .edit))
            }
        }
    }

    /// Counts the seconds where they can be seen, since the panel is gone by then, and where the
    /// capture can still be called off. Windows of this app are never in the picture.
    private func count(down seconds: Int, to mode: Mode) {
        countdown = context.after(1) { [weak self] in
            if seconds > 1 { self?.count(down: seconds - 1, to: mode) } else { self?.shoot(mode) }
        }
        context.host.announce(Headline(title: "Capture in \(seconds) s.", detail: "Open what should be in it.",
                                       offer: .init("Cancel") { [weak self] in self?.countdown?.release() }, time: 1))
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
        // A frame alone is asked for by a recording, which takes it from the stage itself.
        case nil, .area:
            break
        case .copy(let shot):
            guard let data = Export.png(shot.image, scale: shot.scale) else { return }
            world.copyImage(data)
            context.host.flash()
            context.host.acknowledge()
            // Copied by a slip of the hand where it should have been saved: the way is still open.
            confirm(shot, "Copied", offer: ("Save…", { [weak self] in self?.save(shot) }))
        case .save(let shot):
            save(shot)
        case .pin(let shot):
            if let url = keep(shot, copies: false) { togglePin(CaptureItem(url: url, preview: nil)) }
        case .read(let shot):
            await read(shot)
        }
    }

    /// Saves a capture under the name and in the place the user gives it. The folder that was
    /// chosen is the one offered the next time, so that a row of captures goes to one place
    /// without choosing it again.
    private func save(_ shot: Shot) {
        let folder = settings.lastFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }.flatMap { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? url : nil
        } ?? world.folder
        if folder == world.folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        guard let url = world.ask(Export.title(at: world.now(), in: folder), folder) else {
            // Backed out of the dialog: what was drawn is not lost for that.
            if let data = Export.png(shot.image, scale: shot.scale) { world.copyImage(data) }
            return announce(Headline(title: "Not saved.", detail: "The capture is on the clipboard instead."))
        }
        do {
            try Export.write(shot.image, scale: shot.scale, to: url)
            settings.lastFolder = url.deletingLastPathComponent().path
            settings.saved = Array(([url.path] + settings.saved.filter { $0 != url.path }).prefix(Self.latest))
            try? preferences.save(settings)
            context.host.flash()
            context.host.acknowledge()
            look()
            confirm(shot, "Saved", offer: ("Show", { [weak self] in self?.world.reveal(url) }))
        } catch {
            announce(Headline(title: "The capture could not be saved.", detail: url.path, isAlert: true))
        }
    }

    /// Says what became of a capture where it can be seen: the picture draws back into the
    /// corner of the display and stands there for a few seconds, with one thing still on offer.
    private func confirm(_ shot: Shot, _ title: String, offer: (title: String, run: @MainActor () -> Void)) {
        slip?.release()
        let close = world.slip(Slip(shot: shot, title: title, offer: offer))
        let end = context.after(world.slipSeconds) { [weak self] in self?.slip?.release() }
        slip = context.hold("Shows what became of the capture") { [weak self] in
            end.release()
            close()
            self?.slip = nil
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

    // MARK: Recording

    var isRecording: Bool { recordingSince != nil }

    func toggleRecording() {
        if isRecording { stopRecording() } else { record(.screen) }
    }

    func setRecordsSound(_ isOn: Bool) {
        settings.recordsSound = isOn
        try? preferences.save(settings)
    }

    /// Starts a recording. The panel gets out of the way first; for an area the user draws the
    /// frame on the frozen displays, and the recording begins once it is accepted.
    func record(_ reel: Reel) {
        guard !isBusy, !isRecording, mayLook(for: "Recording") else { return }
        context.host.dismiss()
        isBusy = true
        Task {
            defer { isBusy = false }
            let targets: [Target]
            switch reel {
            case .screen: targets = [.display(world.displayUnderPointer())]
            case .display(let id): targets = [.display(id)]
            case .everything: targets = world.displays().map { .display($0.id) }
            case .area:
                let frozen = await freeze()
                guard !frozen.isEmpty else {
                    return announce(Headline(title: "macOS did not hand over the picture.", detail: "Check Screen Recording under Privacy & Security.", isAlert: true))
                }
                guard case .area(let frame, let display)? = await world.stage(frozen, .pick, await world.shooter.windows(), .frame) else { return }
                targets = [.area(frame, on: display)]
            }
            var started: [(tape: any Tape, url: URL)] = [], begun: [Target] = [], reason = "Check Screen Recording under Privacy & Security."
            let moment = world.now(), onEnd = whenItEndsByItself
            for target in targets {
                // What the Mac plays goes into the first file: the same sound twice helps nobody.
                let take = Take(target, hasSound: settings.recordsSound && started.isEmpty)
                do {
                    let url = try Export.movie(in: world.folder, at: moment, besides: started.map(\.url))
                    started.append((try await world.recorder.start(take, to: url, onEnd: onEnd), url))
                    begun.append(target)
                } catch {
                    reason = error.localizedDescription
                }
            }
            // A display that did not start does not keep the others from being recorded.
            guard !started.isEmpty else { return announce(Headline(title: "The recording did not start.", detail: reason, isAlert: true)) }
            began(started, of: name(of: begun))
            sayItRuns()
        }
    }

    /// A display that is unplugged, or the user ending it from the menu bar of macOS: the file
    /// is finished like after any other stop.
    private var whenItEndsByItself: @Sendable () -> Void {
        { [weak self] in Task { @MainActor in self?.stopRecording() } }
    }

    /// What a recording is of, in a word or two.
    private func name(of targets: [Target]) -> String {
        guard targets.count == 1 else { return "\(targets.count) displays" }
        guard case .display(let id) = targets[0] else { return "an area" }
        return world.displays().first { $0.id == id }?.name ?? "the display"
    }

    /// For whoever started it by a shortcut; the open panel says it by itself. Windows of this
    /// app are not in the movie.
    private func sayItRuns() {
        guard !isOnScreen else { return }
        context.host.announce(Headline(title: "Recording \(subject).", detail: recordKeys.map { "\($0) ends it." },
                                       offer: .init("Stop") { [weak self] in self?.stopRecording() }, time: 5))
    }

    func began(_ started: [(tape: any Tape, url: URL)], of subject: String) {
        tapes = started
        self.subject = subject
        recordingSince = world.now()
        tick()
        // Switching the module off ends the recording and still finishes its file.
        reelHold = context.hold(started.count == 1 ? "Records the screen" : "Records \(started.count) displays") { [weak self] in self?.stopRecording() }
        // Counted only while somebody looks at them. The menu bar says that a recording runs,
        // not for how long: a number that changes every second there would cost more than the
        // recording can spare.
        reelClock = context.sample(every: 1, "Counts the seconds of the recording") { [weak self] in self?.tick() }
        context.host.flash()
    }

    private func tick() {
        guard let recordingSince else { return }
        elapsed = world.now().timeIntervalSince(recordingSince)
    }

    /// Ends the recording and finishes its files.
    func stopRecording() {
        guard isRecording else { return }
        let tapes = self.tapes, hold = reelHold, reveal = world.reveal
        (self.tapes, recordingSince, reelHold) = ([], nil, nil)
        reelClock?.release()
        reelClock = nil
        hold?.release()
        context.host.finish { [self] in
            var kept: [(url: URL, seconds: TimeInterval)] = []
            for (tape, url) in tapes {
                if let seconds = await tape.stop() { kept.append((url, seconds)) }
            }
            look()
            guard let first = kept.first else {
                return announce(Headline(title: "Nothing was recorded.", detail: "macOS handed over no picture.", isAlert: true))
            }
            announce(Headline(title: kept.count == 1 ? "Recording saved." : "\(kept.count) recordings saved.", detail: "\(Movie.clock(first.seconds)) · \(first.url.lastPathComponent)",
                              offer: .init("Show") { reveal(first.url) }))
            context.host.acknowledge()
        }
    }

    func play(_ movie: CaptureItem) {
        guard FileManager.default.fileExists(atPath: movie.url.path) else { return gone(movie) }
        world.play(movie.url)
    }

    // MARK: The latest

    func copy(_ item: CaptureItem) {
        guard let data = try? Data(contentsOf: item.url) else { return gone(item) }
        world.copyImage(data)
        show(Headline(title: "Copied.", detail: item.url.lastPathComponent))
    }

    /// Reads the words in a capture and copies them.
    func copyText(of item: CaptureItem) {
        guard let shot = Export.load(item.url) else { return gone(item) }
        Task { await read(shot) }
    }

    /// Copies a recording as the file it is.
    func copyFile(_ item: CaptureItem) {
        guard FileManager.default.fileExists(atPath: item.url.path) else { return gone(item) }
        world.copyFile(item.url)
        show(Headline(title: "Copied.", detail: "Paste it into a folder, a mail or a chat."))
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
        show(Headline(title: item.isMovie ? "That recording is gone." : "That capture is gone.", detail: "The file was moved or deleted.", isAlert: true))
        look()
    }

    /// How many captures and recordings are shown: three rows of three.
    nonisolated static let latest = 9
    /// The longer side of a preview, in pixels.
    nonisolated static let previewSide = 264

    /// Reads the newest captures and recordings, from the folder and wherever they were saved by
    /// hand. They are listed at once; previews that are still missing follow one by one, the
    /// newest first, because a large picture takes its time.
    private func look() {
        let folder = world.folder, elsewhere = settings.saved.map { URL(fileURLWithPath: $0) }
        looks += 1
        let round = looks
        Task { [weak self] in
            let (pictures, movies) = await background {
                // One file, however it is spelled: /var and /private/var are the same place.
                func key(_ url: URL) -> String { url.resolvingSymlinksInPath().path }
                var seen = Set<String>(), pictures: [URL] = []
                for url in Export.recent(in: folder, limit: Self.latest) + elsewhere where FileManager.default.fileExists(atPath: url.path) {
                    if seen.insert(key(url)).inserted { pictures.append(url) }
                }
                func items(_ urls: [URL]) -> [CaptureItem] { urls.map { CaptureItem(url: $0, facts: Export.facts(of: $0)) } }
                let newest = items(pictures).sorted { ($0.facts?.date ?? .distantPast) > ($1.facts?.date ?? .distantPast) }
                return (Array(newest.prefix(Self.latest)), items(Export.recordings(in: folder, limit: Self.latest)))
            }
            guard let self, round == looks else { return }
            // A file that is still the same keeps what is known about it.
            let known = Dictionary((recent + self.movies).map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
            func kept(_ item: CaptureItem) -> CaptureItem {
                guard let last = known[item.url], last.facts?.date == item.facts?.date, last.facts?.bytes == item.facts?.bytes else { return item }
                return last
            }
            let (new, newMovies) = (pictures.map(kept), movies.map(kept))
            if recent != new { recent = new }
            if self.movies != newMovies { self.movies = newMovies }
            for item in new where item.preview == nil {
                let found = await background { CaptureItem(url: item.url, facts: item.facts, preview: Export.thumbnail(of: item.url, side: Self.previewSide)) }
                guard round == looks else { return }
                if let index = recent.firstIndex(where: { $0.url == item.url }) { recent[index] = found }
            }
            for item in newMovies where item.facts?.seconds == nil {
                guard let reel = await world.reel(item.url), round == looks, let index = self.movies.firstIndex(where: { $0.url == item.url }) else { continue }
                self.movies[index].preview = reel.poster
                self.movies[index].facts?.seconds = reel.seconds
            }
        }
    }

    // MARK: Internals

    /// Says something that nobody may be looking at the panel for, which is closed after every
    /// capture: below the status item, and still in the header if the panel opens soon after.
    private func announce(_ headline: Headline) {
        show(headline)
        guard !isOnScreen else { return }
        context.host.flash()
        context.host.announce(headline)
    }

    private func show(_ notice: Headline) {
        self.notice = notice
        noticeEnd?.release()
        noticeEnd = context.after(notice.isAlert ? 30 : 12) { [weak self] in self?.notice = nil }
    }
}
