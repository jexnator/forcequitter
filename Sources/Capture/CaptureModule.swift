import CaptureCore
import DesignKit
import ModuleKit
import SwiftUI

/// Pictures of the screen: a frame, a window or a whole display, the text inside a frame, an
/// editor for arrows, steps, notes and hiding things, and captures pinned above everything else.
/// And movies of it: one display, every display, or a frame.
public enum CaptureModule {
    public static let manifest = ModuleManifest(
        id: "capture", title: "Capture", symbol: "camera.viewfinder",
        summary: "Screenshots to draw on, text, recordings",
        probe: {
            CGPreflightScreenCaptureAccess() ? .ready : .limited("Needs Screen Recording under Privacy & Security. macOS asks at the first capture.")
        }
    ) { CaptureModel(context: $0) }
}

extension CaptureModel: ForcequitterModule {
    public var headline: Headline {
        if isRecording {
            // Among the recordings the running one has a row with its own Stop: the headline leaves it there.
            return Headline(title: "Recording.", detail: Movie.clock(elapsed) + " so far." + (recordKeys.map { " \($0) ends it from any app." } ?? ""), isAlert: true,
                            offer: area == .video ? nil : .init("Stop") { [weak self] in self?.stopRecording() })
        }
        if let notice { return notice }
        if !isAllowed {
            return Headline(title: "Capture needs your say.", detail: "macOS asks for Screen Recording at the first capture.")
        }
        if area == .video {
            return Headline(title: "What should be in the movie?", detail: recordKeys.map { "\($0) starts and ends a recording from any app." } ?? "A display, all of them, or a frame you draw.")
        }
        return Headline(title: "What should be in the picture?", detail: keys(for: .pick).map { "\($0) starts a capture from any app." } ?? "Draw on it right where you took it.")
    }

    public var scopes: [Scope] {
        Area.allCases.map { Scope(id: $0.rawValue, title: $0.title) }
    }

    public var scope: Scope.ID {
        get { area.rawValue }
        set { area = Area(rawValue: newValue) ?? .picture }
    }

    public var isSearchable: Bool { false }

    public var states: [ActiveState] {
        var states: [ActiveState] = []
        if isRecording {
            states.append(ActiveState(id: "capture.recording", symbol: "record.circle", title: "Recording \(Movie.clock(elapsed))") { [weak self] in self?.stopRecording() })
        }
        if pinned > 0 {
            states.append(ActiveState(id: "capture.pins", symbol: "pin.fill", title: pinned == 1 ? "1 pin" : "\(pinned) pins") { [weak self] in self?.unpinAll() })
        }
        return states
    }

    /// A recording shows in the menu bar for as long as it runs: nobody should be recorded
    /// without seeing it, least of all the one who started it.
    public var indicators: [Indicator] {
        isRecording ? [Indicator(id: "capture.recording", text: "REC", gauge: .ring(1), isAlert: true)] : []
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
        guard !isRecording else {
            return [Command(id: "capture.record.stop", title: "End the recording", detail: Movie.clock(elapsed), icon: .symbol("stop.circle")) { [weak self] in self?.stopRecording() }] + commands
        }
        commands += [
            Command(id: "capture.record", title: "Record this display", icon: .symbol("record.circle")) { [weak self] in self?.record(.screen) },
            Command(id: "capture.record.area", title: "Record an area", detail: "Draw a frame around it", icon: .symbol("rectangle.dashed")) { [weak self] in self?.record(.area) },
        ]
        if displays.count > 1 {
            commands += displays.map { display in
                Command(id: "capture.record.\(display.id)", title: "Record \(display.name)", icon: .symbol("record.circle")) { [weak self] in self?.record(.display(display.id)) }
            }
            commands.append(Command(id: "capture.record.everything", title: "Record all displays", detail: "One file each", icon: .symbol("display.2")) { [weak self] in
                self?.record(.everything)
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
                switch model.area {
                case .picture: picture
                case .video: video
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder private var picture: some View {
        row("viewfinder", "Area or window", "Drag, or click a window") { keyed(.pick) { PillButton("Capture") { model.shoot(.pick) } } }
        row("display", "This display", model.displays.count > 1 ? "At the pointer" : "All of it") {
            keyed(.screen) {
                PillButton("5 s", symbol: "timer") { model.shoot(.screen, after: 5) }.help("Capture in five seconds, with time to open a menu")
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
            let isPinned = model.isPinned(item), facts = model.facts[item.url]
            LatestRow(title: Self.when(facts?.date), detail: Self.detail(facts, isPinned: isPinned), isAccent: isPinned, isPicked: model.unfolded == item.url,
                      onPick: { pick(item.url) }) {
                Thumbnail(image: item.preview)
            } primary: {
                PillButton("Copy") { model.copy(item) }
            } options: {
                [Option("Edit", symbol: "pencil.tip.crop.circle") { model.edit(item) },
                 Option(isPinned ? "Take down" : "Pin on screen", symbol: isPinned ? "pin.slash" : "pin") { model.togglePin(item) },
                 Option("Show in Finder", symbol: "folder", note: item.url.deletingLastPathComponent().lastPathComponent) { model.reveal(item) },
                 Option("Move to Trash", symbol: "trash", isGrave: true) { pick(nil); model.trash(item) }]
            }
        }
    }

    @ViewBuilder private var video: some View {
        if model.isRecording {
            ListRow(title: "Recording", detail: Movie.clock(model.elapsed), detailTint: Theme.accent) {
                SymbolIcon("record.circle")
            } trailing: {
                PillButton("Stop") { model.stopRecording() }
            }
        } else {
            row("display", "This display", model.displays.count > 1 ? "At the pointer" : "All of it") {
                HStack(spacing: 6) {
                    if let keys = model.recordKeys {
                        Button { model.showShortcuts() } label: { KeyCap(keys).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .help("Starts and ends a recording in every app. Click to give it other keys.")
                            .accessibilityLabel("Shortcut \(keys). Change")
                    }
                    PillButton("Record") { model.record(.screen) }
                }
            }
            if model.displays.count > 1 {
                ForEach(model.displays) { display in
                    row("display", display.name, "The whole display") { PillButton("Record") { model.record(.display(display.id)) } }
                }
                row("display.2", "All displays", "One file each, started together") { PillButton("Record") { model.record(.everything) } }
            }
            row("rectangle.dashed", "An area", "Draw a frame and put it right") { PillButton("Record") { model.record(.area) } }
        }
        row("speaker.wave.2", "Sound of the Mac", "What it plays goes into the movie") {
            Toggle("Sound of the Mac", isOn: Binding(get: { model.settings.recordsSound }, set: { model.setRecordsSound($0) })).toggleStyle(SwitchStyle())
                .disabled(model.isRecording)
        }
        SectionTitle("Latest")
        if model.movies.isEmpty {
            Text("Nothing recorded yet.")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.tertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
        ForEach(model.movies, id: \.self) { movie in
            let facts = model.facts[movie]
            LatestRow(title: Self.when(facts?.date), detail: Self.detail(facts, isPinned: false), isAccent: false, isPicked: model.unfolded == movie,
                      onPick: { pick(movie) }) {
                SymbolIcon("film")
            } primary: {
                PillButton("Play", symbol: "play.fill") { model.play(movie) }
            } options: {
                [Option("Show in Finder", symbol: "folder", note: movie.deletingLastPathComponent().lastPathComponent) { model.reveal(movie) },
                 Option("Move to Trash", symbol: "trash", isGrave: true) { pick(nil); model.trash(movie) }]
            }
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
    /// The row whose menu is unfolded; a second click folds it again.
    private func pick(_ url: URL?) {
        withAnimation(.easeOut(duration: 0.15)) { model.unfolded = model.unfolded == url ? nil : url }
    }

    /// When a capture was made, the way one says it: "Today, 15:50", "Yesterday, 09:12",
    /// "Monday, 18:03", "20 Dec, 15:50".
    static func when(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return "Some time ago" }
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday, \(time)" }
        if let week = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)), date >= week {
            return "\(date.formatted(.dateTime.weekday(.wide))), \(time)"
        }
        let isThisYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return isThisYear ? "\(date.formatted(.dateTime.day().month(.abbreviated))), \(time)" : date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// How large it is: pixels for a picture, bytes for both. A pinned picture says so first.
    static func detail(_ facts: Export.Facts?, isPinned: Bool) -> String {
        var parts: [String] = isPinned ? ["Pinned"] : []
        if let pixels = facts?.pixels { parts.append("\(Int(pixels.width)) × \(Int(pixels.height))") }
        if let bytes = facts?.bytes { parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
        return parts.joined(separator: " · ")
    }
}

/// One of the latest captures: a click unfolds what can be done with it, the button at its end
/// does what is done most.
private struct LatestRow<Icon: View, Primary: View>: View {
    let title: String
    let detail: String
    let isAccent: Bool
    let isPicked: Bool
    let onPick: () -> Void
    @ViewBuilder let icon: Icon
    @ViewBuilder let primary: Primary
    let options: () -> [Option]

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onPick) {
                ListRow(title: title, detail: detail, detailTint: isAccent ? Theme.accent : Theme.tertiary, isLit: isPicked || isHovered) {
                    icon
                } trailing: {
                    HStack(spacing: 8) {
                        primary
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                            .rotationEffect(.degrees(isPicked ? 180 : 0))
                            .frame(width: 12)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(isPicked ? .isSelected : [])
            .accessibilityHint("Shows what can be done with it")
            if isPicked {
                OptionMenu(options()).padding(.leading, 51).padding(.trailing, 10).padding(.top, 2).padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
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
