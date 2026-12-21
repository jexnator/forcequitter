import AppKit
import DesignKit
import ModuleKit
import SwiftUI

/// Every module with its switch and what it costs right now, followed by the app's own settings.
struct ModulesSheet: View {
    let shell: ShellModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(shell.registry.manifests) { manifest in ModuleRow(shell: shell, manifest: manifest) }
                SectionTitle("Forcequitter")
                if !shell.registry.states.isEmpty {
                    ListRow(title: "Everything back to macOS", detail: "Stops everything that is active") {
                        SymbolIcon("arrow.uturn.backward")
                    } trailing: {
                        PillButton("End all") { shell.registry.revertAll() }
                    }
                }
                ListRow(title: "Launch at login", detail: "Blocks only hold while Forcequitter runs") {
                    SymbolIcon("power")
                } trailing: {
                    Toggle("Launch at login", isOn: Binding(get: { shell.host.launchesAtLogin }, set: { _ in shell.toggleLaunchAtLogin() }))
                        .toggleStyle(SwitchStyle())
                }
                ListRow(title: "Shortcuts", detail: shortcuts) {
                    SymbolIcon("command")
                } trailing: {
                    PillButton("Open", action: shell.openShortcuts)
                }
                ListRow(title: "Root access", detail: root.detail) {
                    SymbolIcon(shell.host.root == .on ? "lock.open.fill" : "lock.fill")
                } trailing: {
                    if let action = root.action { PillButton(action, action: shell.switchRoot) }
                }
                ListRow(title: "Quit Forcequitter", detail: version) {
                    SymbolIcon("xmark")
                } trailing: {
                    PillButton("Quit") { NSApp.terminate(nil) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
    }

    private var shortcuts: String {
        let count = shell.host.shortcuts.entries.count { $0.shortcut != nil }
        return count == 0 ? "Keys that work in every app" : "\(count) work in every app"
    }

    private var root: (detail: String, action: String?) {
        switch shell.host.root {
        case .on: ("On, root programs can be ended", "Turn off")
        case .off: ("Off, root programs stay out of reach", "Turn on")
        case .needsApproval: ("Waits for you in System Settings", "Approve")
        case .unavailable: ("Needs a developer-signed build", nil)
        }
    }

    private var version: String {
        "Version " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "in development")
    }
}

/// Every shortcut that works in all apps, the shell's and the modules', with the keys it has.
/// A click on the keys waits for new ones; the cross takes them away.
struct ShortcutsSheet: View {
    let shell: ShellModel

    var body: some View {
        let book = shell.host.shortcuts
        if book.entries.isEmpty {
            EmptyState("No shortcuts on offer.")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(groups(book.entries), id: \.self) { group in
                        SectionTitle(group)
                        ForEach(book.entries.filter { $0.group == group }) { entry in row(entry, in: book) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
        }
    }

    /// The app's own shortcuts first, then each module's in the order of the list of modules.
    private func groups(_ entries: [ShortcutBook.Entry]) -> [String] {
        let order = [ShellModel.name] + shell.registry.manifests.map(\.title)
        let names = entries.map(\.group).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return names.sorted { (order.firstIndex(of: $0) ?? order.count) < (order.firstIndex(of: $1) ?? order.count) }
    }

    private func row(_ entry: ShortcutBook.Entry, in book: ShortcutBook) -> some View {
        let isWaiting = book.recording == entry.id, note = note(entry, isWaiting: isWaiting)
        return ListRow(title: entry.title, detail: note.text, detailTint: note.tint) {
            switch entry.icon {
            case .share(let share): ShareIcon(share)
            case .file(let path): FileIcon(path)
            case .symbol(let name): SymbolIcon(name)
            case nil: SymbolIcon(shell.registry.manifests.first { $0.title == entry.group }?.symbol ?? "command")
            }
        } trailing: {
            HStack(spacing: 6) {
                if entry.isChanged, let fallback = entry.fallback, !isWaiting {
                    Button { restore(entry, to: fallback) } label: {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                            .frame(width: 28, height: 28)
                            .background(Theme.control, in: Circle())
                            .overlay(Circle().strokeBorder(Theme.rim, lineWidth: 1))
                    }
                    .buttonStyle(Pressable())
                    .help("Back to \(fallback.label)")
                    .accessibilityLabel("Back to \(fallback.label)")
                }
                KeyRecorder(keys: entry.shortcut?.label, isWaiting: isWaiting) {
                    book.record(isWaiting ? nil : entry.id)
                } onClear: {
                    book.set(nil, for: entry.id)
                }
            }
        }
    }

    private func note(_ entry: ShortcutBook.Entry, isWaiting: Bool) -> (text: String, tint: Color) {
        if isWaiting { return ("Press the keys now, Esc leaves it", Theme.accent) }
        if let missed = entry.missed { return ("\(missed.label) is held by something else", Theme.accent) }
        if entry.shortcut == nil { return (entry.fallback.map { "No keys, was \($0.label)" } ?? "No keys", Theme.tertiary) }
        return ("", Theme.tertiary)
    }

    private func restore(_ entry: ShortcutBook.Entry, to fallback: Shortcut) {
        switch shell.host.shortcuts.reset(entry.id) {
        case nil: break
        case .own(let other): shell.host.announce("\(fallback.label) is taken.", detail: "“\(other)” has it. Clear that one first.", isAlert: true)
        case .foreign: shell.host.announce("\(fallback.label) is taken.", detail: "macOS or another app keeps that shortcut.", isAlert: true)
        }
    }
}

private struct ModuleRow: View {
    let shell: ShellModel
    let manifest: ModuleManifest

    var body: some View {
        let isOn = shell.registry.enabled.contains(manifest.id)
        let availability = shell.registry.availability(of: manifest.id)
        let status = status(isOn: isOn, availability)
        ListRow(title: manifest.title, detail: status.text, detailTint: status.tint, detailLines: 2) {
            SymbolIcon(manifest.symbol)
        } trailing: {
            Toggle(manifest.title, isOn: Binding(get: { isOn }, set: { shell.setEnabled(manifest.id, $0) }))
                .toggleStyle(SwitchStyle())
                .disabled(!isOn && availability.isUnavailable)
        }
        .help(status.text)
    }

    /// What the module does, until it holds something: then what it holds at this moment, which
    /// is what it costs. Either way the reason first, if this Mac cannot give it everything it wants.
    private func status(isOn: Bool, _ availability: Availability) -> (text: String, tint: Color) {
        switch availability {
        case .unavailable(let reason): return (reason, Theme.tertiary)
        case .limited(let reason): return (reason, Theme.accent)
        case .ready:
            let holdings = isOn ? shell.registry.holdings(of: manifest.id) : []
            return holdings.isEmpty ? (manifest.summary, Theme.tertiary) : (holdings.joined(separator: " · "), Theme.secondary)
        }
    }
}

private extension Availability {
    var isUnavailable: Bool {
        if case .unavailable = self { true } else { false }
    }
}

/// The command palette: everything the switched-on modules and the app itself can do, found by typing.
struct PaletteList: View {
    let shell: ShellModel

    var body: some View {
        let commands = shell.commands
        if commands.isEmpty {
            EmptyState("Nothing to run.")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                            let isOn = index == shell.highlighted
                            Button { shell.run(command) } label: {
                                ListRow(title: command.title, detail: command.detail ?? "", isLit: isOn) {
                                    switch command.icon {
                                    case .symbol(let name): SymbolIcon(name)
                                    case .file(let path): FileIcon(path)
                                    case .share(let share): ShareIcon(share)
                                    }
                                } trailing: {
                                    if isOn { KeyCap("↩") }
                                }
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Theme.accent.opacity(isOn ? 0.7 : 0), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .id(command.id)
                            .accessibilityLabel(command.title)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                }
                .onChange(of: shell.highlighted) { _, index in
                    if commands.indices.contains(index) { proxy.scrollTo(commands[index].id) }
                }
            }
        }
    }
}
