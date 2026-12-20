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
                // Every shortcut that works in all apps, the shell's and the modules', in one list.
                SectionTitle("Shortcuts in every app")
                ForEach(shell.host.shortcuts.entries) { entry in
                    let isWaiting = shell.host.shortcuts.recording == entry.id
                    ListRow(title: entry.title, detail: isWaiting ? "Press the keys now, Esc gives up" : entry.shortcut == nil ? "No keys" : "",
                            detailTint: isWaiting ? Theme.accent : Theme.tertiary) {
                        SymbolIcon("command")
                    } trailing: {
                        HStack(spacing: 6) {
                            if let shortcut = entry.shortcut, !isWaiting { KeyCap(shortcut.label) }
                            if !isWaiting {
                                PillButton(entry.shortcut == nil ? "Set" : "Change") { shell.host.shortcuts.record(entry.id) }
                                if entry.shortcut != nil { PillButton("Clear") { shell.host.shortcuts.set(nil, for: entry.id) } }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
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

    /// Off: what switching it on gets you. On: what it holds at this moment. Either way the
    /// reason first, if this Mac cannot give the module everything it wants.
    private func status(isOn: Bool, _ availability: Availability) -> (text: String, tint: Color) {
        switch availability {
        case .unavailable(let reason): return (reason, Theme.tertiary)
        case .limited(let reason): return (reason, Theme.accent)
        case .ready:
            guard isOn else { return (manifest.summary, Theme.tertiary) }
            let holdings = shell.registry.holdings(of: manifest.id)
            return (holdings.isEmpty ? "Idle, nothing running" : holdings.joined(separator: " · "), Theme.secondary)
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
