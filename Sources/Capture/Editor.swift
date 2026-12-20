import AppKit
import CaptureCore
import DesignKit
import SwiftUI

/// The editor for a capture that is already a file: the same canvas and tools as right after
/// taking it, in a window that is there while it is open and gone when it closes.
@MainActor
enum Editor {
    private static var open: [URL: (window: NSWindow, watcher: Watcher)] = [:]

    /// Opens a capture. Nil if the file is gone or the user closed the window without a wish.
    static func edit(_ url: URL) async -> Stage.Outcome? {
        if let window = open[url]?.window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return nil
        }
        guard let shot = Export.load(url), let model = CanvasModel(shot: shot) else { return nil }
        return await withCheckedContinuation { continuation in
            show(url, shot: shot, model: model) { continuation.resume(returning: $0) }
        }
    }

    /// Builds the window. `onDone` is called once, when it closes.
    private static func show(_ url: URL, shot: Shot, model: CanvasModel, onDone: @escaping @MainActor (Stage.Outcome?) -> Void) {
        do {
            var answer: Stage.Outcome?, isAnswered = false
            let screen = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame.size
            // The capture at its own size where it fits, with room for the tools above it.
            let width = min(max(CGFloat(shot.image.width) / shot.scale + 48, Toolbar.bar.width + 32), screen.width * 0.9)
            let height = min(max(CGFloat(shot.image.height) / shot.scale + EditorPane.tools.height + 56, 420), screen.height * 0.9)
            let window = EditorWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                                      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = url.deletingPathExtension().lastPathComponent
            window.isReleasedWhenClosed = false
            window.minSize = CGSize(width: Toolbar.bar.width + 32, height: 400)
            let canvas = CanvasView(model: model)
            func finish(_ outcome: (Shot) -> Stage.Outcome) {
                answer = model.rendered().map { outcome(Shot(image: $0, scale: shot.scale)) }
                window.close()
            }
            let actions = CanvasActions(copy: { finish { .copy($0) } }, save: { finish { .save($0) } }, pin: { finish { .pin($0) } },
                                        read: { answer = .read(shot); window.close() }, close: { window.close() })
            window.contentView = EditorPane(canvas: canvas, model: model, actions: actions)
            window.onKey = { event in
                // While text is typed only its styles are keys of the editor; the rest is the text's.
                guard model.typing == nil else { return canvas.handle(event) }
                let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
                switch (flags, event.charactersIgnoringModifiers?.lowercased() ?? "") {
                case ([.command], "c"): actions.copy()
                case ([.command], "s"): actions.save()
                default: return canvas.handle(event)
                }
                return true
            }
            window.center()
            // Closing the window, by a wish or by its button, lets go of the picture and answers.
            let watcher = Watcher {
                canvas.close()
                open[url]?.window.contentView = nil
                open[url] = nil
                guard !isAnswered else { return }
                isAnswered = true
                onDone(answer)
            }
            window.delegate = watcher
            open[url] = (window, watcher)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(canvas)
        }
    }

    private final class Watcher: NSObject, NSWindowDelegate {
        private let onClose: @MainActor () -> Void

        init(onClose: @escaping @MainActor () -> Void) {
            self.onClose = onClose
        }

        func windowWillClose(_ notification: Notification) {
            onClose()
        }
    }
}

/// A window that shows its keys to the editor before anyone else.
private final class EditorWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
    }
}

/// The tools on top, and under them the capture as large as fits and never larger than it is.
/// The room for the tools' second row is always kept: the capture must not move under the
/// pointer when that row comes out.
final class EditorPane: NSView {
    /// What the tools take, both rows.
    static let tools = Toolbar.size(hasDrawer: true)

    private let canvas: CanvasView
    private let tools: NSView
    /// Size of the capture in pixels, and its pixels per point.
    private let size: CGSize
    private let scale: CGFloat

    init(canvas: CanvasView, model: CanvasModel, actions: CanvasActions) {
        self.canvas = canvas
        // The first row stays where it is; the second comes out under it.
        tools = NSHostingView(rootView: Toolbar(model: model, actions: actions).frame(height: Self.tools.height, alignment: .top))
        size = model.size
        scale = model.shot.scale
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(tools)
        addSubview(canvas)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor(Theme.canvas).cgColor
    }

    override func layout() {
        super.layout()
        tools.frame = CGRect(x: (bounds.width - Self.tools.width) / 2, y: 10, width: Self.tools.width, height: Self.tools.height)
        let room = CGRect(x: 16, y: Self.tools.height + 26, width: bounds.width - 32, height: bounds.height - Self.tools.height - 42)
        let fit = min(room.width / max(size.width, 1), room.height / max(size.height, 1), 1 / scale)
        let fitted = CGSize(width: (size.width * fit).rounded(), height: (size.height * fit).rounded())
        canvas.frame = CGRect(x: room.midX - fitted.width / 2, y: room.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }
}
