import CaptureCore
import DesignKit
import ModuleKit
import SwiftUI

/// Pictures of the screen: a frame, a window or a whole display, the text inside a frame, an
/// editor for arrows, steps, notes and hiding things, and captures pinned above everything else.
public enum CaptureModule {
    public static let manifest = ModuleManifest(
        id: "capture", title: "Capture", symbol: "camera.viewfinder",
        summary: "Screenshots with arrows and steps, text reading, pins",
        probe: {
            CGPreflightScreenCaptureAccess() ? .ready : .limited("Needs Screen Recording under Privacy & Security. macOS asks at the first capture.")
        }
    ) { CaptureModel(context: $0) }
}

extension CaptureModel: ForcequitterModule {
    public var headline: Headline {
        if let notice { return notice }
        if !isAllowed {
            return Headline(title: "Capture needs your say.", detail: "macOS asks for Screen Recording at the first capture.")
        }
        return Headline(title: "What should be in the picture?", detail: "Every capture is saved and lands on the clipboard.")
    }

    public var isSearchable: Bool { false }

    public var states: [ActiveState] {
        pinned == 0 ? [] : [ActiveState(id: "capture.pins", symbol: "pin.fill", title: pinned == 1 ? "1 pin" : "\(pinned) pins") { [weak self] in self?.unpinAll() }]
    }

    public func view() -> AnyView {
        AnyView(CaptureView(model: self))
    }

    public func commands(matching query: String) -> [Command] {
        var commands = [
            Command(id: "capture.area", title: "Capture an area", detail: "Drag a frame", icon: .symbol("viewfinder")) { [weak self] in self?.shoot(.area) },
            Command(id: "capture.window", title: "Capture a window", detail: "Click it", icon: .symbol("macwindow")) { [weak self] in self?.shoot(.window) },
            Command(id: "capture.screen", title: "Capture the screen", icon: .symbol("display")) { [weak self] in self?.shoot(.screen) },
            Command(id: "capture.screen.5", title: "Capture the screen in 5 seconds", icon: .symbol("timer")) { [weak self] in self?.shoot(.screen, after: 5) },
            Command(id: "capture.text", title: "Copy text from the screen", detail: "Drag a frame around it", icon: .symbol("text.viewfinder")) { [weak self] in
                self?.shoot(.text)
            },
        ]
        if pinned > 0 {
            commands.append(Command(id: "capture.unpin", title: "Take down all pins", icon: .symbol("pin.slash")) { [weak self] in self?.unpinAll() })
        }
        return commands
    }
}

struct CaptureView: View {
    let model: CaptureModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                row("viewfinder", "Area", "Drag a frame around it") { PillButton("Capture") { model.shoot(.area) } }
                row("macwindow", "Window", "Click the one you mean") { PillButton("Capture") { model.shoot(.window) } }
                row("display", "Screen", "The whole display") {
                    HStack(spacing: 6) {
                        PillButton("In 5 s") { model.shoot(.screen, after: 5) }
                        PillButton("Capture") { model.shoot(.screen) }
                    }
                }
                row("text.viewfinder", "Text", "Reads what is in a frame and copies it") { PillButton("Read") { model.shoot(.text) } }
                SectionTitle("Latest")
                if model.recent.isEmpty {
                    Text("Nothing captured yet.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
                ForEach(model.recent) { item in
                    ListRow(title: Self.time(of: item), detail: Self.day(of: item)) {
                        Thumbnail(image: item.preview)
                    } trailing: {
                        HStack(spacing: 5) {
                            PillButton("Edit") { model.edit(item) }
                            PillButton(model.isPinned(item) ? "Unpin" : "Pin") { model.togglePin(item) }
                            PillButton("Copy") { model.copy(item) }
                        }
                    }
                    .contextMenu {
                        Button("Show in Finder") { model.reveal(item) }
                        Button("Move to Trash") { model.trash(item) }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        ListRow(title: title, detail: detail) { SymbolIcon(symbol) } trailing: { trailing() }
    }

    /// The file's name carries when it was taken: "Capture 2026-12-20 at 17.50.12".
    private static func parts(of item: CaptureItem) -> (day: String, time: String) {
        let words = item.url.deletingPathExtension().lastPathComponent.split(separator: " ")
        guard words.count >= 4 else { return ("", item.url.lastPathComponent) }
        return (String(words[1]), words[3].replacingOccurrences(of: ".", with: ":"))
    }

    static func time(of item: CaptureItem) -> String { parts(of: item).time }
    static func day(of item: CaptureItem) -> String { parts(of: item).day }
}

/// A small preview with the proportions of a row's icon.
private struct Thumbnail: View {
    let image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
            } else {
                Theme.control
            }
        }
        .frame(width: 30, height: 30)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
