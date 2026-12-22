import AppKit
import ForcequitterKit
import Foundation
import Launcher
import SwiftUI
import Telemetry
import Testing
@testable import DesignKit
@testable import Forcequitter
@testable import ModuleKit
@testable import Processes

/// Drives the shell the way the panel does: with key events and the composer's text.
@MainActor
@Suite(.serialized)
struct ShellTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "forcequitter-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// The shipped modules against real processes, with their files in a temporary folder and
    /// root access fixed to off, so neither the user's block list nor the helper is touched.
    private func liveShell() -> (shell: ShellModel, pulse: Pulse) {
        let host = ModuleHost(root: .off), pulse = Pulse()
        let registry = Registry(manifests: Roster.modules, defaults: Roster.defaults, host: host, pulse: pulse, directory: directory)
        return (ShellModel(registry: registry, host: host, pulse: pulse, directory: directory, userName: "Ada"), pulse)
    }

    private func press(_ shell: ShellModel, _ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = []) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        return event.map(shell.handle) ?? false
    }

    private enum Code {
        static let `return`: UInt16 = 36, tab: UInt16 = 48, escape: UInt16 = 53, down: UInt16 = 125, up: UInt16 = 126, k: UInt16 = 40, comma: UInt16 = 43
    }

    @Test func thePanelRendersLiveDataInBothAppearances() async throws {
        let (shell, _) = liveShell()
        shell.panelDidOpen()
        defer { shell.panelDidClose() }
        #expect(shell.headline.title.hasPrefix("Who has to go"))
        for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            let bitmap = try #require(Preview.render(PanelView(shell: shell), size: Theme.panelSize, appearance: appearance))
            // The canvas colour in the middle of the top edge proves the view was drawn, not a blank bitmap.
            let canvas = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 6))
            #expect(canvas.alphaComponent > 0.99)
            #expect(appearance == .darkAqua ? canvas.brightnessComponent < 0.2 : canvas.brightnessComponent > 0.9)
            // Opt-in export for a look at the real thing; never written by default, it shows what runs on this Mac.
            if let directory = ProcessInfo.processInfo.environment["FORCEQUITTER_RENDER_DIR"] {
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appending(path: "live-\(name).png"))
            }
        }
        // With the export asked for, every other module is shown as well, with what this Mac has to offer.
        guard let directory = ProcessInfo.processInfo.environment["FORCEQUITTER_RENDER_DIR"] else { return }
        for manifest in Roster.modules.dropFirst() {
            shell.setEnabled(manifest.id, true)
            shell.open(manifest.id)
            // Hardware takes a moment to answer.
            try await Task.sleep(for: .milliseconds(1200))
            let bitmap = try #require(Preview.render(PanelView(shell: shell), size: Theme.panelSize, appearance: .darkAqua))
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appending(path: "live-\(manifest.id.rawValue).png"))
        }
    }

    @Test func everyShippedModuleCostsNothingWhileIdleAndLeavesNothingBehind() throws {
        final class Witness {
            var context: ModuleContext?
            weak var module: (any ForcequitterModule)?
        }
        for manifest in Roster.modules {
            let witness = Witness(), host = ModuleHost(root: .off), pulse = Pulse()
            let watched = ModuleManifest(id: manifest.id, title: manifest.title, symbol: manifest.symbol, summary: manifest.summary) { context in
                let module = manifest.make(context)
                witness.context = context
                witness.module = module
                return module
            }
            // A folder of its own, so that what one module leaves behind is not the next one's starting point.
            let registry = Registry(manifests: [watched], defaults: [manifest.id], host: host, pulse: pulse,
                                    directory: directory.appending(path: manifest.id.rawValue))
            let context = try #require(witness.context, "\(manifest.title) was not switched on")

            // Switched on with the panel closed: it may wait for events, but nothing ticks.
            #expect(!pulse.isRunning, "\(manifest.title) ticks with the panel closed")

            registry.panel(isOpen: true)
            registry.panel(isOpen: true, isCovered: true)
            #expect(!pulse.isRunning, "\(manifest.title) ticks while it cannot be seen")
            registry.panel(isOpen: false)
            #expect(!pulse.isRunning)

            registry.setEnabled(manifest.id, false)
            #expect(witness.module == nil, "\(manifest.title) is still alive after being switched off")
            #expect(context.isClear, "\(manifest.title) left something in its ledger")
        }
    }

    @Test func thePaletteFindsACommandAndRunsIt() throws {
        let shell = Preview.shell([ProcessesPreview.scenes[0].manifest])
        let module = try #require(shell.registry.current)
        #expect(shell.overlay == nil && shell.prompt == "Search")
        // What a button does stands in the empty field while the pointer is on it, with its key.
        shell.pointed = "processes.quit"
        #expect(shell.prompt == "Force quit (↩)")
        shell.pointed = ShellModel.paletteShortcut
        #expect(shell.prompt == "Commands of all modules (⌘K)")
        shell.pointed = "gone"
        #expect(shell.prompt == "Search", "a button that is not there says nothing")
        shell.pointed = nil

        #expect(press(shell, Code.k, "k", .command))
        #expect(shell.overlay == .palette && shell.prompt == "Run a command")
        // Before anything is typed, the line below says by example what it understands.
        #expect(shell.headline == Headline(title: "What now, jexnator?", detail: "Try “quit mail”."))
        // Typed text goes to the palette now, not to the module's search.
        shell.text = "blocked"
        #expect(module.query.isEmpty)
        #expect(shell.commands.first?.title == "Show blocked programs")
        #expect(press(shell, Code.return))
        #expect(shell.overlay == nil && module.scope == "3" && shell.text.isEmpty)

        // An empty palette is a menu of everything: what was used leads, then the modules, then the app itself.
        #expect(press(shell, Code.k, "k", .command))
        #expect(shell.commands.prefix(2).map(\.title) == ["Show blocked programs", "Show apps"] && shell.commands.last?.title == "Quit Forcequitter")
        #expect(shell.commands.contains { $0.title == "Turn off Processes" })
        #expect(press(shell, Code.down) && press(shell, Code.down) && shell.highlighted == 2)
        #expect(press(shell, Code.up) && shell.highlighted == 1)
        shell.text = "zzz"
        #expect(shell.commands.isEmpty && shell.highlighted == 0)
        #expect(shell.headline.detail == "No match for “zzz”.")

        // Escape first empties the field, then leaves the palette.
        #expect(press(shell, Code.escape) && shell.overlay == .palette && shell.text.isEmpty)
        #expect(press(shell, Code.escape) && shell.overlay == nil)
    }

    @Test func keysReachTheModuleOnScreenAndItsButtons() throws {
        let scene = try #require(ProcessesPreview.scenes.first { $0.name == "system" })
        let shell = Preview.shell([scene.manifest])
        let module = try #require(shell.registry.current)
        var closed = 0
        shell.close = { closed += 1 }

        // ⌃⇥ walks the scopes in both directions and wraps around.
        #expect(module.scope == "2")
        #expect(press(shell, Code.tab, "\t", .control) && module.scope == "3")
        #expect(press(shell, Code.tab, "\t", .control) && module.scope == "4")
        #expect(press(shell, Code.tab, "\t", .control) && module.scope == "0")
        #expect(press(shell, Code.tab, "\t", [.control, .shift]) && module.scope == "4")
        // Without Control it goes to the next control, of which there is none here, and never out of the text field.
        #expect(press(shell, Code.tab, "\t") && module.scope == "4" && !shell.keys.hasFocus)
        module.scope = "0"

        // Typing searches the module, and the arrow keys move its highlight.
        shell.text = "hud"
        #expect(module.query == "hud" && shell.text == "hud")
        #expect(module.actions.first { $0.role == .primary }?.isEnabled == true)
        // Escape goes to the module first: it empties the search, then drops the ticks. The panel
        // only closes once the module has nothing left to clear.
        #expect(press(shell, Code.escape) && module.query.isEmpty && closed == 0)
        #expect(press(shell, 0, "a", .command))
        #expect(module.actions.first { $0.role == .primary }?.count == 7)
        #expect(press(shell, Code.escape) && closed == 0)
        #expect(module.actions.first { $0.role == .primary }?.isEnabled == false)
        #expect(press(shell, Code.escape) && closed == 1)

        // A key the shell has no use for goes on to the text field.
        #expect(!press(shell, 0, "a"))
        #expect(!press(shell, 7, "x", .command))
    }

    @Test func theListOfModulesIsHomeWhenNothingIsSwitchedOn() throws {
        let shell = Preview.shell([ProcessesPreview.scenes[0].manifest])
        var closed = 0
        shell.close = { closed += 1 }
        #expect(press(shell, Code.comma, ",", .command) && shell.overlay == .modules)
        #expect(shell.headline.title == "Modules" && shell.prompt == "Search modules and settings")
        // Typing over the list searches modules, settings and everything else.
        shell.text = "root"
        #expect(shell.overlay == .palette)
        #expect(press(shell, Code.escape) && press(shell, Code.escape) && shell.overlay == nil)

        shell.setEnabled("processes", false)
        #expect(shell.registry.current == nil && shell.overlay == .modules)
        #expect(shell.headline.title == "Modules")
        // There is nothing to go back to: the header button stays put and Escape closes the panel.
        shell.toggleModules()
        #expect(shell.overlay == .modules)
        #expect(press(shell, Code.escape) && closed == 1)
        #expect(shell.commands.contains { $0.title == "Turn on Processes" })

        shell.setEnabled("processes", true)
        #expect(shell.registry.active == "processes")
        #expect(press(shell, 18, "1", .command) && shell.overlay == nil)
        shell.panelDidClose()
        shell.panelDidOpen()
        #expect(shell.overlay == nil)
    }

    @Test func thePaletteCompletesSuggestsAndRemembers() throws {
        let manifests = [ProcessesPreview.scenes[0].manifest, LauncherPreview.manifest]
        func shell() -> ShellModel {
            let host = ModuleHost(root: .off), pulse = Pulse()
            let registry = Registry(manifests: manifests, defaults: manifests.map(\.id), host: host, pulse: pulse, directory: directory)
            let shell = ShellModel(registry: registry, host: host, pulse: pulse, directory: directory, userName: "Ada")
            shell.panelDidOpen()
            return shell
        }
        var first = shell()
        // The launcher has no screen: the dock is hidden and the panel shows the process lists.
        #expect(first.registry.dock.map(\.id) == ["processes"] && first.overlay == nil)

        #expect(press(first, Code.k, "k", .command))
        #expect(first.completion == nil)
        first.text = "cal"
        // What was typed is the beginning of the first hit: the rest is offered, and Tab takes it.
        #expect(first.commands.first?.title == "Calculator" && first.completion == "culator")
        #expect(press(first, Code.down) && first.completion == "endar")
        #expect(press(first, Code.tab, "\t") && first.text == "Calendar" && first.completion == nil)
        // A sum leads the list and has nothing to complete.
        first.text = "2 + 2"
        #expect(first.commands.first?.title == "= 4" && first.completion == nil)
        #expect(press(first, Code.tab, "\t") && first.text == "2 + 2")
        // Typed in the middle of a name, nothing can be completed at the cursor.
        first.text = "lendar"
        #expect(first.commands.first?.title == "Calendar" && first.completion == nil)

        // What is run often comes first the next time, also after a restart.
        for _ in 0..<2 {
            first.text = "quit forcequitter"
            first.text = ""
            if first.overlay != .palette { first.togglePalette() }
            let command = try #require(first.commands.first { $0.title == "Show blocked programs" })
            first.run(command)
        }
        first = shell()
        first.togglePalette()
        #expect(first.commands.first?.title == "Show blocked programs")
        // Answers are made anew every time and are not counted.
        first.text = "2 + 2"
        first.run(try #require(first.commands.first))
        first.togglePalette()
        #expect(first.commands.first?.title == "Show blocked programs")
    }

    @Test func shortcutsAreRecordedCheckedAndRememberedInOneList() throws {
        let manifests = [ProcessesPreview.scenes[0].manifest]
        var registered: [String?] = []
        let taken: Set<String> = ["⌘Space"]
        func shell() -> ShellModel {
            // A book that keeps its choices in the test's folder and takes nothing from this Mac.
            let book = ShortcutBook(directory: directory) { _, shortcut in
                registered.append(shortcut?.label)
                return shortcut.map { !taken.contains($0.label) } ?? true
            }
            let host = ModuleHost(root: .off, shortcuts: book), pulse = Pulse()
            let registry = Registry(manifests: manifests, defaults: manifests.map(\.id), host: host, pulse: pulse, directory: directory)
            let shell = ShellModel(registry: registry, host: host, pulse: pulse, directory: directory, userName: "Ada")
            book.offer("test.other", "Do something else", group: "Capture", fallback: Shortcut.shiftCommand(0, "A")) {}
            book.offer(ShellModel.paletteShortcut, "Open the palette", group: ShellModel.name) {}
            return shell
        }
        // Keys are recorded in the open panel, whose header says what became of them.
        let first = shell(), book = first.host.shortcuts
        first.panelDidOpen()
        #expect(book.label(ShellModel.paletteShortcut) == nil && book.label("test.other") == "⇧⌘A")

        // While recording, every key goes to the recorder. A key without ⌘, ⌥ or ⌃ is waited out.
        book.record(ShellModel.paletteShortcut)
        #expect(press(first, 40, "k") && book.recording == ShellModel.paletteShortcut)
        // What macOS does not give away is refused, and nothing changes.
        #expect(press(first, 49, " ", .command) && book.recording == nil)
        #expect(book.label(ShellModel.paletteShortcut) == nil && first.headline.title == "⌘Space is taken." && first.headline.isAlert)
        // Keys that another entry of the app has are not handed out twice.
        book.record(ShellModel.paletteShortcut)
        #expect(press(first, 0, "a", [.shift, .command]))
        #expect(first.headline.detail == "“Do something else” has it. Clear that one first." && book.label(ShellModel.paletteShortcut) == nil)

        book.record(ShellModel.paletteShortcut)
        #expect(press(first, 49, " ", .option))
        #expect(book.label(ShellModel.paletteShortcut) == "⌥Space" && first.headline == Headline(title: "⌥Space is set.", detail: "Open the palette, from any app."))
        book.record(ShellModel.paletteShortcut)
        #expect(press(first, Code.escape) && book.label(ShellModel.paletteShortcut) == "⌥Space")
        book.record(ShellModel.paletteShortcut)
        #expect(press(first, 40, "k", [.control, .option, .shift, .command]) && book.label(ShellModel.paletteShortcut) == "⌃⌥⇧⌘K")
        // Taking the keys away from an entry is remembered like giving it others.
        book.set(nil, for: "test.other")
        #expect(book.label("test.other") == nil && registered.contains("⌃⌥⇧⌘K"))
        #expect(book.entries.map(\.isChanged) == [true, true] && book.entries.map(\.group) == ["Capture", ShellModel.name])

        // The next launch finds every choice again, also the choice to have none.
        let second = shell().host.shortcuts
        #expect(second.label(ShellModel.paletteShortcut) == "⌃⌥⇧⌘K" && second.label("test.other") == nil)
        // Closing the panel gives up a recording that was not finished.
        book.record("test.other")
        first.panelDidClose()
        #expect(book.recording == nil)
        // The keys an entry came with are one click away, and the choice is forgotten with them.
        #expect(book.reset("test.other") == nil && book.label("test.other") == "⇧⌘A" && book.entries[0].isChanged == false)
        #expect(shell().host.shortcuts.label("test.other") == "⇧⌘A")
        // An entry that is withdrawn gives its keys back.
        registered = []
        book.withdraw(ShellModel.paletteShortcut)
        #expect(registered == [nil] && book.entries.map(\.id) == ["test.other"])

        // Keys that something else on this Mac holds are named, not silently dropped.
        let crowded = ShortcutBook(directory: nil) { _, shortcut in shortcut?.label != "⇧⌘A" }
        crowded.offer("one", "First", group: "Capture", fallback: Shortcut.shiftCommand(0, "A")) {}
        crowded.offer("two", "Second", group: "Capture", fallback: Shortcut.shiftCommand(1, "S")) {}
        crowded.offer("three", "Third", group: "Windows", fallback: Shortcut.shiftCommand(1, "S")) {}
        crowded.offer("four", "Fourth", group: "Capture") {}
        #expect(crowded.entries.map(\.id) == ["one", "two", "four", "three"], "what belongs together stands together")
        #expect(crowded.entries.map { $0.shortcut?.label } == [nil, "⇧⌘S", nil, nil] && crowded.entries.map { $0.missed?.label } == ["⇧⌘A", nil, nil, "⇧⌘S"])
        #expect(crowded.entries.allSatisfy { !$0.isChanged })
        #expect(crowded.reset("one") == .foreign && crowded.reset("three") == .own("Second"))

        // What a shortcut does can be drawn: a sign of its own, or the part of a display a window takes.
        crowded.offer("five", "Left half", group: "Windows", icon: .share(CGRect(x: 0, y: 0, width: 0.5, height: 1))) {}
        #expect(crowded.entries.first { $0.id == "five" }?.icon == .share(CGRect(x: 0, y: 0, width: 0.5, height: 1)))
        #expect(crowded.entries.first { $0.id == "four" }?.icon == nil, "without one the module's sign stands for it")
    }

    @Test func aNumberNeverLeavesItsUnitAtTheEndOfALine() {
        let held = "moved 220 MB · over Wi-Fi 6, 5 GHz, 80 MHz · 3 processes at 62 %".holdingUnits
        #expect(held == "moved 220\u{00A0}MB · over Wi-Fi 6, 5\u{00A0}GHz, 80\u{00A0}MHz · 3\u{00A0}processes at 62\u{00A0}%")
        #expect("No number here.".holdingUnits == "No number here." && "Wi-Fi 6, done".holdingUnits == "Wi-Fi 6, done")
    }

    @Test func theArrowKeysWalkThroughTheControlsAndReturnPressesTheOneTheyAreOn() throws {
        let keys = KeyFocus()
        var pressed: [String] = [], level = 8
        // Three rows: a switch at the right, two buttons side by side, a slider across the row.
        let ids = (0..<4).map { _ in UUID() }
        keys.place(ids[0], frame: CGRect(x: 330, y: 100, width: 34, height: 20), activate: { pressed.append("switch") }, adjust: nil)
        keys.place(ids[1], frame: CGRect(x: 220, y: 150, width: 60, height: 28), activate: { pressed.append("left") }, adjust: nil)
        keys.place(ids[2], frame: CGRect(x: 290, y: 151, width: 74, height: 28), activate: { pressed.append("right") }, adjust: nil)
        keys.place(ids[3], frame: CGRect(x: 20, y: 200, width: 344, height: 40), activate: {}, adjust: { level += $0 })
        var revealed: [CGRect] = []
        keys.onReveal = { revealed.append($0) }
        #expect(!keys.hasFocus && !keys.activate() && !keys.adjust(by: 1))

        // The first key lands on the first control; down goes to the row below, to what is nearest.
        #expect(keys.move(.down) && keys.current == ids[0] && revealed.count == 1)
        #expect(keys.move(.down) && keys.current == ids[2], "the button under the switch, not the one further left")
        #expect(keys.move(.left) && keys.current == ids[1] && keys.move(.right) && keys.current == ids[2])
        // At the end of a row, right goes on in reading order; at the very end there is nowhere to go.
        #expect(keys.move(.right) && keys.current == ids[3] && !keys.move(.right) && !keys.move(.down))
        // A slider is moved by left and right instead of pressed.
        #expect(keys.isAdjustable && keys.adjust(by: 1) && keys.adjust(by: -1) && keys.adjust(by: -1) && level == 7)
        // Up from the slider: the row above, and in it the button nearest to straight above.
        #expect(keys.move(.up) && keys.current == ids[1] && keys.activate() && keys.move(.up) && keys.activate() && pressed == ["left", "switch"])
        #expect(!keys.move(.up) && keys.current == ids[0])
        // Going backwards first lands on the last control.
        keys.clear()
        #expect(keys.move(.up) && keys.current == ids[3])
        // What stands above the page: the arrows lead there and do not start there. Tab starts
        // with it, goes through everything in reading order, and round again both ways.
        let aside = UUID()
        keys.place(aside, frame: CGRect(x: 180, y: 40, width: 40, height: 16), isAside: true, activate: {}, adjust: nil)
        keys.clear()
        #expect(keys.move(.down) && keys.current == ids[0] && keys.move(.up) && keys.current == aside)
        keys.clear()
        for id in [aside, ids[0], ids[1], ids[2], ids[3], aside] {
            #expect(keys.step(by: 1) && keys.current == id)
        }
        #expect(keys.step(by: -1) && keys.current == ids[3])
        keys.clear()
        #expect(keys.step(by: -1) && keys.current == ids[3])
        // A control that goes away takes the keys with it, and an empty page has nowhere to go.
        keys.remove(ids[3])
        #expect(!keys.hasFocus)
        (ids + [aside]).forEach(keys.remove)
        #expect(!keys.move(.down) && !keys.move(.left) && !keys.step(by: 1))
    }

    /// Has something to offer, something active and one button, and writes down what was pressed.
    private final class Busy: ForcequitterModule {
        var pressed: [String] = []

        func start() {}
        var headline: Headline { Headline(title: "Done.", detail: "It can be taken back.", offer: .init("Undo") { [weak self] in self?.pressed.append("offer") }) }
        var states: [ActiveState] { [ActiveState(id: "on", symbol: "circle", title: "Running") { [weak self] in self?.pressed.append("chip") }] }
        func view() -> AnyView { AnyView(PillButton("Go") { [weak self] in self?.pressed.append("button") }) }
    }

    @Test func tabReachesWhatAMessageOffersAndWhatIsActive() throws {
        let host = ModuleHost(root: .off), pulse = Pulse()
        let manifest = ModuleManifest(id: "busy", title: "Busy", symbol: "circle", summary: "") { _ in Busy() }
        let registry = Registry(manifests: [manifest], defaults: ["busy"], host: host, pulse: pulse, directory: directory)
        let shell = ShellModel(registry: registry, host: host, pulse: pulse, directory: directory, userName: "Ada")
        shell.panelDidOpen()
        let module = try #require(registry.module("busy") as? Busy)
        _ = Preview.render(PanelView(shell: shell), size: Theme.panelSize, appearance: .darkAqua) {
            for _ in 0..<4 { #expect(press(shell, Code.tab, "\t") && press(shell, Code.return)) }
            #expect(module.pressed == ["offer", "chip", "button", "offer"])
            // Down starts on the page itself, and up leads from there to what stands above it.
            shell.keys.clear()
            #expect(press(shell, Code.down) && press(shell, 49, " ") && press(shell, Code.up) && press(shell, 49, " "))
            #expect(module.pressed.suffix(2) == ["button", "chip"])
        }
        // In the palette Tab completes, and never leaves the text field.
        shell.togglePalette()
        #expect(press(shell, Code.tab, "\t") && !shell.keys.hasFocus)
    }

    @Test func theShellHandsTheKeysToTheControlsUnlessTheModuleOrTheTextWantsThem() throws {
        let manifests = [ProcessesPreview.scenes[0].manifest]
        let host = ModuleHost(root: .off), pulse = Pulse()
        let registry = Registry(manifests: manifests, defaults: manifests.map(\.id), host: host, pulse: pulse, directory: directory)
        let shell = ShellModel(registry: registry, host: host, pulse: pulse, directory: directory, userName: "Ada")
        shell.panelDidOpen()
        var pressed = 0, level = 0
        let button = UUID(), slider = UUID()
        func place() {
            shell.keys.place(button, frame: CGRect(x: 300, y: 100, width: 60, height: 28), activate: { pressed += 1 }, adjust: nil)
            shell.keys.place(slider, frame: CGRect(x: 20, y: 160, width: 340, height: 40), activate: {}, adjust: { level += $0 })
        }

        // Over the list of modules there is no module to ask: the keys go to the controls.
        shell.toggleModules()
        place()
        #expect(press(shell, Code.down) && shell.keys.current == button)
        #expect(press(shell, Code.return) && pressed == 1 && press(shell, 49, " ") && pressed == 2, "Return and Space both press it")
        #expect(press(shell, Code.down) && shell.keys.current == slider && press(shell, 124) && press(shell, 124) && press(shell, 123) && level == 1)
        // Escape takes the keys off first, and only then closes what is open.
        #expect(press(shell, Code.escape) && !shell.keys.hasFocus && shell.overlay == .modules)
        #expect(press(shell, Code.escape) && shell.overlay == nil)

        // With the keys on nothing, left and right turn the pages of the module, and stop at the last one.
        place()
        let module = try #require(registry.current), pages = module.scopes.map(\.id)
        try #require(pages.count > 1)
        #expect(press(shell, 124) && module.scope == pages[1] && !shell.keys.hasFocus)
        #expect(press(shell, 123) && module.scope == pages[0] && press(shell, 123) && module.scope == pages[0])
        // On a module with a list of its own, up and down are the list's, and the keys leave the controls.
        #expect(shell.keys.move(.down) && shell.keys.current == button)
        #expect(press(shell, 124) && shell.keys.current == slider && module.scope == pages[0], "with the keys on a control, right goes to the next one")
        #expect(press(shell, Code.down) && !shell.keys.hasFocus)
        // With text in the field, left and right move the caret and Space is a space.
        shell.text = "saf"
        #expect(!press(shell, 124) && !press(shell, 123) && !press(shell, 49, " "))
        shell.text = ""
        // In the palette the arrow keys walk through the commands, never through controls behind it.
        shell.togglePalette()
        #expect(press(shell, Code.down) && !shell.keys.hasFocus && !press(shell, 124))
        // Closing the panel takes the keys off.
        shell.togglePalette()
        #expect(shell.keys.move(.down) && shell.keys.hasFocus)
        shell.panelDidClose()
        #expect(!shell.keys.hasFocus)
    }

    @Test func theFirstStartShowsAllThereIs() throws {
        let manifests = [ProcessesPreview.scenes[0].manifest]
        let host = ModuleHost(root: .off), pulse = Pulse()
        let registry = Registry(manifests: manifests, defaults: manifests.map(\.id), host: host, pulse: pulse, directory: directory)
        let shell = ShellModel(registry: registry, host: host, pulse: pulse, directory: directory, userName: "Ada")
        shell.panelDidOpen()
        shell.welcome()
        #expect(shell.overlay == .modules && shell.headline.title == "Welcome, Ada.")
        // It is said once: whoever comes back to the list finds it under its own name.
        shell.toggleModules()
        #expect(shell.overlay == nil)
        shell.toggleModules()
        #expect(shell.headline.title == "Modules")
        // Closing the panel ends the welcome as well.
        shell.toggleModules()
        shell.welcome()
        shell.panelDidClose()
        shell.panelDidOpen()
        #expect(shell.overlay == nil && !shell.isNew)
    }

    @Test func theShortcutsHaveAPageOfTheirOwn() throws {
        let manifests = [ProcessesPreview.scenes[0].manifest]
        let host = ModuleHost(root: .off), pulse = Pulse()
        let registry = Registry(manifests: manifests, defaults: manifests.map(\.id), host: host, pulse: pulse, directory: directory)
        let shell = ShellModel(registry: registry, host: host, pulse: pulse, directory: directory, userName: "Ada")
        host.shortcuts.offer(ShellModel.paletteShortcut, "Open the palette", group: ShellModel.name) {}
        shell.panelDidOpen()
        // From a module, by its keys: back leads to the module.
        host.showShortcuts()
        #expect(shell.overlay == .shortcuts && shell.headline.title == "Shortcuts")
        #expect(press(shell, Code.escape) && shell.overlay == nil)
        // From the list of modules: back leads there.
        shell.toggleModules()
        shell.openShortcuts()
        host.shortcuts.record(ShellModel.paletteShortcut)
        #expect(shell.headline.title == "Press the keys now.")
        // The first Escape gives up the recording, the second leaves the page.
        #expect(press(shell, Code.escape) && shell.overlay == .shortcuts && host.shortcuts.recording == nil)
        #expect(press(shell, Code.escape) && shell.overlay == .modules)
        // By command, by link and by key.
        #expect(shell.commands.contains { $0.id == "shell.shortcuts" })
        #expect(ShellModel.Link(try #require(URL(string: "forcequitter://shortcuts"))) == .shortcuts)
        #expect(press(shell, 44, "/", .command) && shell.overlay == .shortcuts && press(shell, 44, "/", .command) && shell.overlay == .modules)
        // Typing there searches everything, as it does over the list of modules.
        shell.openShortcuts()
        shell.text = "qu"
        #expect(shell.overlay == .palette)
    }

    @Test func aShortcutFromBeforeTheListMovesIntoIt() throws {
        let manifests = [ProcessesPreview.scenes[0].manifest]
        let old = Store<Shortcut>(file: directory.appending(path: "shortcut.json"))
        try old.save(Shortcut.shiftCommand(40, "K"))
        let host = ModuleHost(root: .off), pulse = Pulse()
        let registry = Registry(manifests: manifests, defaults: manifests.map(\.id), host: host, pulse: pulse, directory: directory)
        let shell = ShellModel(registry: registry, host: host, pulse: pulse, directory: directory, userName: "Ada")
        host.shortcuts.offer(ShellModel.paletteShortcut, "Open the palette", group: ShellModel.name) {}
        shell.adoptOldShortcut()
        #expect(host.shortcuts.label(ShellModel.paletteShortcut) == "⇧⌘K" && old.load() == nil)
    }

    @Test func macOSAcceptsAShortcutAndGivesItBack() throws {
        // The real registration, with a combination nobody uses: all four modifiers and F13.
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option, .shift, .command], timestamp: 0,
                                                  windowNumber: 0, context: nil, characters: "\u{F710}", charactersIgnoringModifiers: "\u{F710}",
                                                  isARepeat: false, keyCode: 105))
        let shortcut = try #require(Shortcut(event))
        let hotkey = Hotkey {}
        #expect(hotkey.set(shortcut))
        // Setting it again replaces the registration instead of colliding with it.
        #expect(hotkey.set(shortcut))
        #expect(hotkey.set(nil))
    }

    @Test func aModuleCanSpeakInTheHeader() {
        let shell = Preview.shell([ProcessesPreview.scenes[0].manifest, LauncherPreview.manifest])
        shell.host.announce("Copied 42.")
        #expect(shell.headline.title == "Copied 42." && !shell.headline.isAlert)
        shell.host.announce("That did not work.", detail: "Why", isAlert: true)
        #expect(shell.headline == Headline(title: "That did not work.", detail: "Why", isAlert: true))
        // With the panel closed there is no header: the card below the status item takes it.
        var cards: [Headline] = []
        shell.toast = { cards.append($0) }
        shell.panelDidClose()
        shell.host.announce("Sound is muted.")
        #expect(cards == [Headline(title: "Sound is muted.")])
        shell.panelDidOpen()
        #expect(shell.headline.title != "Sound is muted." && cards.count == 1)
    }

    @Test func aCardStandsAsLongAsItTakesToReadIt() {
        #expect(Headline(title: "Muted.").time < Headline(title: "Muted.", detail: "Studio Headphones").time)
        #expect(Headline(title: "Saved.", detail: "In Pictures", offer: .init("Show") {}).time == 8 && Headline(title: "No.", isAlert: true).time == 8)
        #expect(Headline(title: "Capture in 3 s.", offer: .init("Cancel") {}, time: 1).time == 1)
    }

    @Test func linksLeadSomewhereAndNeverDoAnything() throws {
        func link(_ text: String) -> ShellModel.Link? { URL(string: text).flatMap(ShellModel.Link.init) }
        #expect(link("forcequitter://show") == .show(nil))
        #expect(link("forcequitter://show/displays") == .show("displays"))
        // A place within a module, and no more than that: a link does not point at a program.
        #expect(link("forcequitter://show/telemetry/ports") == .show("telemetry", at: "ports"))
        #expect(link("forcequitter://show/processes/load/Applications/Mail.app") == .show("processes", at: "load"))
        #expect(link("forcequitter://modules") == .modules && link("forcequitter://palette") == .palette && link("forcequitter://hide") == .hide)
        // Nothing but places: there is no link that quits, blocks or switches anything.
        for text in ["forcequitter://quit", "forcequitter://run/shell.quit", "forcequitter://block/Safari", "forcequitter://", "https://show", "forcequitter:show"] {
            #expect(link(text) == nil, "\(text) must not be understood")
        }
    }

    @Test func aReadingLeadsIntoTheModuleWhereItsCauseIsFound() throws {
        let shell = Preview.shell([ProcessesPreview.scenes[0].manifest, TelemetryPreview.scenes[0].manifest])
        shell.open("telemetry")
        let processes = try #require(shell.registry.module("processes") as? ProcessesModel), before = processes.order
        #expect(before == .name)
        let program = try #require(processes.programs.first { !$0.isProtected })
        let way = try #require(shell.host.way(to: "processes", "load" + program.id))
        way()
        #expect(shell.registry.active == "processes" && processes.order == .load && processes.cursor == program.id)
        // What it does not know leaves everything as it is.
        shell.open("processes", at: "nowhere")
        #expect(processes.order == .load && processes.cursor == program.id)
        // Links lead to pages of a module the same way.
        shell.open("telemetry", at: "ports")
        #expect(shell.registry.active == "telemetry" && shell.registry.current?.scope == "ports")
        // A module that is switched off is no place to lead to.
        shell.setEnabled("processes", false)
        #expect(shell.host.way(to: "processes", "load") == nil && shell.host.way(to: "nobody") == nil)
    }

    @Test func theShellSpeaksUpAboutRootAccess() {
        let unsigned = Preview.shell([ProcessesPreview.scenes[0].manifest], root: .unavailable)
        unsigned.switchRoot()
        #expect(unsigned.headline.title == "This build has no root access." && unsigned.headline.isAlert)
        #expect(!unsigned.commands.contains { $0.id == "shell.root" })

        // The lock is a switch: one press turns root access off, the next one turns it on again.
        let unlocked = Preview.shell([ProcessesPreview.scenes[0].manifest], root: .on)
        #expect(unlocked.commands.contains { $0.title == "Turn off root access" })
        unlocked.switchRoot()
        #expect(unlocked.host.root == .off && unlocked.headline.title == "Root access is off.")
        #expect(unlocked.commands.contains { $0.title == "Turn on root access…" })
        unlocked.switchRoot()
        #expect(unlocked.host.root == .on && unlocked.headline.title == "Root access is on.")
        // What the shell had to say goes away with the panel.
        unlocked.panelDidClose()
        unlocked.panelDidOpen()
        #expect(unlocked.headline.title == "Who has to go, jexnator?")
    }
}

@MainActor
struct StatusStripTests {
    @Test func aReadingIsSplitIntoSignNumberUnitAndTheRoomItKeeps() {
        #expect(StatusStrip.parts(of: "34%") == ("", "34", "%", ""))
        #expect(StatusStrip.parts(of: "\u{2007}7%") == ("", "7", "%", "\u{2007}"))
        #expect(StatusStrip.parts(of: "17.5G") == ("", "17.5", "G", ""))
        #expect(StatusStrip.parts(of: "↓\u{2007}82K") == ("↓", "82", "K", "\u{2007}"))
        #expect(StatusStrip.parts(of: "91°") == ("", "91", "°", "") && StatusStrip.parts(of: "") == ("", "", "", ""))
        // Nothing to show is no picture; something to show is one, at the screen's sharpness.
        #expect(StatusStrip.image([], isDark: true, scale: 2) == nil)
        let image = StatusStrip.image([Indicator(id: "a", text: "34%", gauge: .ring(0.5))], isDark: false, scale: 2)
        #expect((image?.size.height ?? 0) == 18 && (image?.size.width ?? 0) > 30)
    }

    @Test func theMarkCarriesADotWhileSomethingIsActive() throws {
        func pixel(_ image: NSImage, _ x: Int, _ y: Int) throws -> NSColor {
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36, bitsPerSample: 8, samplesPerPixel: 4,
                                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = image.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            image.draw(in: CGRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
            return try #require(bitmap.colorAt(x: x, y: y))
        }
        // Idle, macOS gives it the ink of the menu bar, and the corner where the dot goes is empty.
        let idle = Mark.statusImage(lit: false), corner = try pixel(idle, 31, 5)
        #expect(idle.isTemplate && corner.alphaComponent < 0.1)
        // With a colour in it, it brings its ink along: white on a dark menu bar, black on a light one.
        for isDark in [true, false] {
            let busy = Mark.statusImage(lit: false, busyOnDark: isDark), dot = try pixel(busy, 31, 5), plate = try pixel(busy, 5, 18)
            #expect(!busy.isTemplate && dot.alphaComponent > 0.9 && dot.blueComponent > dot.greenComponent + 0.2)
            #expect(plate.alphaComponent > 0.9 && (isDark ? plate.redComponent > 0.9 : plate.redComponent < 0.1))
        }
        // Lit, the panel is open and says it better.
        let lit = try pixel(Mark.statusImage(lit: true, busyOnDark: true), 34, 2)
        #expect(lit.alphaComponent < 0.1)
    }

    @Test func theRailHoldsEveryModuleTheAppShips() {
        // At its ease while they all fit, a little less each when there are many, and it scrolls
        // rather than cramp a name.
        #expect(Rail.height(for: 1) == 46 && Rail.height(for: 12) == 46 && Rail.height(for: 13) == 43 && Rail.height(for: 14) == 40 && Rail.height(for: 30) == 38)
        let onRail = Roster.modules.count { $0.placement == .dock }, each = Rail.height(for: onRail)
        #expect(each * CGFloat(onRail) + 3 * CGFloat(onRail - 1) + 36 <= Theme.panelSize.height, "\(onRail) modules at \(each) points do not fit the panel")
    }
}
