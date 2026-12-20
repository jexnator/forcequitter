import AppKit
import CaptureCore
import DesignKit
import Observation
import SwiftUI

/// The editor: a window per capture, there while it is open and gone when it closes.
@MainActor
enum Editor {
    private static var open: [URL: (window: NSWindow, watcher: Watcher)] = [:]

    /// - Parameter onSave: A new capture was written to the folder.
    static func open(_ url: URL, onSave: @escaping @MainActor () -> Void) {
        if let window = open[url]?.window {
            NSApp.activate(ignoringOtherApps: true)
            return window.makeKeyAndOrderFront(nil)
        }
        guard let shot = Export.load(url), let model = EditorModel(shot: shot, onSave: onSave) else { return }
        let screen = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame.size
        // The capture at its own size where it fits, with room for the tools above it.
        let width = min(max(CGFloat(shot.image.width) / shot.scale + 48, 720), screen.width * 0.85)
        let height = min(max(CGFloat(shot.image.height) / shot.scale + 110, 460), screen.height * 0.85)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = url.deletingPathExtension().lastPathComponent
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: EditorView(model: model))
        window.center()
        // Closing the window lets go of the picture and of everything drawn on it.
        let watcher = Watcher {
            open[url]?.window.contentView = nil
            open[url] = nil
        }
        window.delegate = watcher
        open[url] = (window, watcher)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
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

/// What is drawn on one capture, and the picture that shows it.
@MainActor
@Observable
final class EditorModel {
    enum Tool: String, CaseIterable {
        case arrow, box, step, note, hide

        var title: String {
            switch self {
            case .arrow: "Arrow"
            case .box: "Box"
            case .step: "Step"
            case .note: "Note"
            case .hide: "Hide"
            }
        }
    }

    var tool = Tool.arrow
    var noteText = ""
    var isDressed = false {
        didSet { refresh() }
    }
    private(set) var annotations: [Annotation] = []
    /// The working copy with everything drawn on it, as the window shows it.
    private(set) var preview: CGImage
    private(set) var message: String?

    @ObservationIgnored private let shot: Shot
    /// The capture at about screen size. Drawing on this instead of the full picture keeps the
    /// editor quick even on a capture of a 5K display.
    @ObservationIgnored private let base: CGImage
    /// Pixels of the working copy per pixel of the capture.
    @ObservationIgnored private let factor: CGFloat
    @ObservationIgnored private var draft: Annotation?
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private let onSave: @MainActor () -> Void
    @ObservationIgnored private let dressing = Dressing()

    init?(shot: Shot, onSave: @escaping @MainActor () -> Void = {}) {
        let longest = CGFloat(max(shot.image.width, shot.image.height))
        let factor = min(1, 1800 / longest)
        let width = Int((CGFloat(shot.image.width) * factor).rounded()), height = Int((CGFloat(shot.image.height) * factor).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(shot.image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let base = context.makeImage() else { return nil }
        self.shot = shot
        self.base = base
        self.factor = CGFloat(width) / CGFloat(shot.image.width)
        self.onSave = onSave
        preview = base
    }

    /// Pixels of the working copy per point on screen.
    var density: CGFloat { shot.scale * factor }

    /// Where a point of the shown picture lies on the capture.
    /// - Parameter point: Between 0 and 1 in both directions, across the picture as shown.
    func place(_ point: CGPoint) -> CGPoint {
        let padding = isDressed ? (dressing.padding * shot.scale * factor).rounded() : 0
        let x = point.x * CGFloat(preview.width) - padding, y = point.y * CGFloat(preview.height) - padding
        return CGPoint(x: min(max(x / factor, 0), CGFloat(shot.image.width)), y: min(max(y / factor, 0), CGFloat(shot.image.height)))
    }

    /// The pointer went down at `start` and is at `end` now; `isDone` when it was let go.
    func draw(from start: CGPoint, to end: CGPoint, isDone: Bool) {
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        let isLarge = hypot(end.x - start.x, end.y - start.y) >= 6 * shot.scale
        let kind: Annotation.Kind? = switch tool {
        case .arrow: isLarge ? .arrow(from: start, to: end) : nil
        case .box: isLarge ? .box(rect) : nil
        case .hide: isLarge ? .redaction(rect) : nil
        case .step: .step(at: end, number: annotations.count { if case .step = $0.kind { true } else { false } } + 1)
        case .note: .note(at: end, text: noteText.trimmingCharacters(in: .whitespaces).isEmpty ? "Note" : noteText)
        }
        draft = kind.map { Annotation(id: nextID, kind: $0) }
        if isDone, let draft {
            annotations.append(draft)
            nextID += 1
            self.draft = nil
        } else if isDone {
            draft = nil
        }
        message = nil
        refresh()
    }

    func undo() {
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
        refresh()
    }

    private func refresh() {
        let shown = (annotations + [draft].compactMap { $0 }).map { $0.scaled(by: factor) }
        preview = Composer.render(base, annotations: shown, scale: shot.scale * factor, dressing: isDressed ? dressing : nil) ?? base
    }

    /// The finished picture at the full size of the capture.
    func rendered() -> CGImage? {
        Composer.render(shot.image, annotations: annotations, scale: shot.scale, dressing: isDressed ? dressing : nil)
    }

    func copy() {
        guard let image = rendered(), let data = Export.png(image, scale: shot.scale) else { return message = "That did not work." }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: .png)
        message = "Copied"
    }

    func save() {
        guard let image = rendered(), (try? Export.save(image, scale: shot.scale)) != nil else { return message = "That did not work." }
        message = "Saved as a new capture"
        onSave()
    }
}

struct EditorView: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Choice(EditorModel.Tool.allCases.map { ($0, $0.title) }, selection: model.tool) { model.tool = $0 }
                if model.tool == .note {
                    TextField("What it should say", text: $model.noteText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 10)
                        .frame(width: 170, height: 28)
                        .background(Theme.control, in: Capsule())
                }
                PillButton("Undo") { model.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(model.annotations.isEmpty)
                Toggle("Frame", isOn: $model.isDressed).toggleStyle(SwitchStyle())
                Text("Frame").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                Spacer(minLength: 8)
                if let message = model.message {
                    Text(message).font(.system(size: 12)).foregroundStyle(Theme.accent).lineLimit(1)
                }
                PillButton("Copy") { model.copy() }.keyboardShortcut("c", modifiers: .command)
                PillButton("Save") { model.save() }.keyboardShortcut("s", modifiers: .command)
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            GeometryReader { box in
                let size = fitted(in: box.size)
                Image(decorative: model.preview, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { drag in
                        model.draw(from: place(drag.startLocation, in: size), to: place(drag.location, in: size), isDone: false)
                    }.onEnded { drag in
                        model.draw(from: place(drag.startLocation, in: size), to: place(drag.location, in: size), isDone: true)
                    })
                    .position(x: box.size.width / 2, y: box.size.height / 2)
                    .accessibilityLabel("Capture")
            }
            .padding(16)
        }
        .background(Theme.canvas)
        .frame(minWidth: 680, minHeight: 420)
    }

    /// The largest size at which the whole picture fits, never larger than it is.
    private func fitted(in space: CGSize) -> CGSize {
        let width = CGFloat(model.preview.width), height = CGFloat(model.preview.height)
        let fit = min(space.width / width, space.height / height, 1 / model.density)
        return CGSize(width: max(width * fit, 1), height: max(height * fit, 1))
    }

    private func place(_ point: CGPoint, in size: CGSize) -> CGPoint {
        model.place(CGPoint(x: point.x / size.width, y: point.y / size.height))
    }
}
