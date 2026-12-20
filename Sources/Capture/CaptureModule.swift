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
        return Headline(title: "What should be in the picture?", detail: keys(for: .pick).map { "\($0) starts a capture from any app." } ?? "Draw on it right where you took it.")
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
            Command(id: "capture.pick", title: "Capture an area or a window", detail: "Drag a frame or click a window", icon: .symbol("viewfinder")) { [weak self] in self?.shoot(.pick) },
            Command(id: "capture.screen", title: "Capture this display", icon: .symbol("display")) { [weak self] in self?.shoot(.screen) },
            Command(id: "capture.screen.5", title: "Capture this display in 5 seconds", icon: .symbol("timer")) { [weak self] in self?.shoot(.screen, after: 5) },
            Command(id: "capture.text", title: "Copy text from the screen", detail: "Drag a frame around it", icon: .symbol("text.viewfinder")) { [weak self] in
                self?.shoot(.text)
            },
        ]
        // With more than one display each can be named, and all can be taken at once.
        let displays = world.displays()
        if displays.count > 1 {
            commands += displays.map { display in
                Command(id: "capture.display.\(display.id)", title: "Capture \(display.name)", icon: .symbol("display")) { [weak self] in self?.shoot(.display(display.id)) }
            }
            commands.append(Command(id: "capture.everything", title: "Capture all displays", detail: "One file each", icon: .symbol("display.2")) { [weak self] in
                self?.shoot(.everything)
            })
        }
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
                row("viewfinder", "Area or window", "Drag, or click a window") { keyed(.pick) { PillButton("Capture") { model.shoot(.pick) } } }
                row("display", "This display", model.displays.count > 1 ? "At the pointer" : "All of it") {
                    keyed(.screen) {
                        PillButton("5 s") { model.shoot(.screen, after: 5) }.help("Capture in five seconds, with time to open a menu")
                        PillButton("Capture") { model.shoot(.screen) }
                    }
                }
                if model.displays.count > 1 {
                    // Each display by its name, and all of them at once.
                    ForEach(model.displays) { display in
                        row("display", display.name, "The whole display") { PillButton("Capture") { model.shoot(.display(display.id)) } }
                    }
                    row("display.2", "All displays", "One file each, nothing to draw") { PillButton("Capture") { model.shoot(.everything) } }
                }
                row("text.viewfinder", "Text", "Copies what a frame says") { keyed(.text) { PillButton("Read") { model.shoot(.text) } } }
                SectionTitle("Latest")
                if model.recent.isEmpty {
                    Text("Nothing saved yet.")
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

    /// Buttons with the keys that do the same from any app written next to them.
    private func keyed(_ mode: CaptureModel.Mode, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: 6) {
            if let keys = model.keys(for: mode) {
                // The keys are the way to the list where they can be changed.
                Button { model.showShortcuts() } label: { KeyCap(keys).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .help("Works in every app. Click to give it other keys.")
                    .accessibilityLabel("Shortcut \(keys). Change")
            }
            buttons()
        }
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
