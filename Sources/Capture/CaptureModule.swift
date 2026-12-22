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
            return Headline(title: "Recording \(subject).", detail: Movie.clock(elapsed) + " so far." + (recordKeys.map { " \($0) ends it from any app." } ?? ""), isAlert: true,
                            offer: area == .video ? nil : .init("Stop") { [weak self] in self?.stopRecording() })
        }
        if let notice { return notice }
        if !isAllowed {
            return Headline(title: "Capture needs your yes.", detail: "Screen Recording is off for Forcequitter.", offer: .init("Open settings") { [weak self] in self?.askForAccess() })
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
            // Without its time: that is only counted while the panel is open, and the menu bar says this too.
            states.append(ActiveState(id: "capture.recording", symbol: "record.circle", title: "Recording") { [weak self] in self?.stopRecording() })
        }
        if pinned > 0 {
            states.append(ActiveState(id: "capture.pins", symbol: "pin.fill", title: pinned == 1 ? "1 capture pinned" : "\(pinned) captures pinned") { [weak self] in self?.unpinAll() })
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What the pointer is on in the plan of the displays, in words.
    @State private var meant: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !model.isAllowed {
                        gate
                    } else if model.area == .picture {
                        picture
                    } else {
                        video
                    }
                    latest
                }
                .padding(.horizontal, 8)
            }
            .contentMargins(.vertical, 10, for: .scrollContent)
            // The menu under a picture at the lower end comes into view with it.
            .onChange(of: model.unfolded) { _, unfolded in
                guard unfolded != nil else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { proxy.scrollTo(Gallery.menu) }
            }
            .onAppear { if model.unfolded != nil { proxy.scrollTo(Gallery.menu) } }
        }
    }

    /// Stands where the ways to capture would be for as long as macOS hands out no picture. The
    /// button is in the headline above.
    private var gate: some View {
        GuideCard(symbol: "camera.viewfinder", title: "macOS asks before an app sees the screen", subtitle: "Screen & System Audio Recording",
                  text: "Capture takes a picture only when you ask for one. It is kept as a file of yours and sent nowhere.",
                  steps: ["Open Privacy & Security › Screen & System Audio Recording", "Turn on Forcequitter", "Let macOS reopen it"])
    }

    @ViewBuilder private var picture: some View {
        row("viewfinder", "Area or window", "Drag, or click a window") {
            keys(model.keys(for: .pick))
            PillButton("Capture") { model.shoot(.pick) }
        }
        row("display", "This display", model.displays.count > 1 ? "At the pointer" : "All of it") {
            keys(model.keys(for: .screen))
            PillButton("5 s", symbol: "timer") { model.shoot(.screen, after: 5) }.help("Capture in five seconds, with time to open a menu")
            PillButton("Capture") { model.shoot(.screen) }
        }
        choice("Capture", all: "One file each, nothing to draw") { model.shoot($0.map { .display($0) } ?? .everything) }
        row("text.viewfinder", "Text", "Copies what a frame says") {
            keys(model.keys(for: .text))
            PillButton("Read") { model.shoot(.text) }
        }
    }

    @ViewBuilder private var video: some View {
        if model.isRecording {
            ListRow(title: "Recording \(model.subject)", detail: Movie.clock(model.elapsed), detailTint: Theme.accent) {
                SymbolIcon("record.circle")
            } trailing: {
                PillButton("Stop") { model.stopRecording() }
            }
        } else {
            row("display", "This display", model.displays.count > 1 ? "At the pointer" : "All of it") {
                keys(model.recordKeys)
                PillButton("Record") { model.record(.screen) }
            }
            choice("Record", all: "One file each, started together") { model.record($0.map { .display($0) } ?? .everything) }
            row("rectangle.dashed", "An area", "Draw a frame and put it right") { PillButton("Record") { model.record(.area) } }
        }
        row("speaker.wave.2", "Sound of the Mac", "What it plays goes into the movie") {
            Toggle("Sound of the Mac", isOn: Binding(get: { model.settings.recordsSound }, set: { model.setRecordsSound($0) })).toggleStyle(SwitchStyle())
                .disabled(model.isRecording)
        }
    }

    /// With more than one display: any of them by a click on where it stands, or all at once.
    @ViewBuilder private func choice(_ verb: String, all: String, onPick: @escaping (CGDirectDisplayID?) -> Void) -> some View {
        if model.displays.count > 1 {
            row("display.2", "Any display", meant ?? "Click on it") {
                DisplayMap(displays: model.displays, verb: verb, onHover: { meant = $0?.name }) { onPick($0.id) }
                PillButton("All") { onPick(nil) }
                    .onHover { meant = $0 ? all : nil }
                    .help(all)
                    .padding(.leading, 4)
            }
        }
    }

    @ViewBuilder private var latest: some View {
        let isPicture = model.area == .picture, items = isPicture ? model.recent : model.movies
        // Nothing to show and nothing to say while the guide stands above.
        if !items.isEmpty || model.isAllowed {
            SectionTitle("Latest")
            Gallery(model: model, items: items)
        }
        if items.isEmpty, model.isAllowed {
            Text(isPicture ? "What you save shows up here, to copy, to draw on, or to drag into another app." : "Recordings show up here, to play or to drag into another app.")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        ListRow(title: title, detail: detail) { SymbolIcon(symbol) } trailing: { HStack(spacing: 6) { trailing() } }
    }

    /// The keys that do the same from any app, and the way to the list where they can be changed.
    @ViewBuilder private func keys(_ label: String?) -> some View {
        if let label {
            Button { model.showShortcuts() } label: { KeyCap(label).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("Works in every app. Click to give it other keys.")
                .accessibilityLabel("Shortcut \(label). Change")
        }
    }
}
