import AppKit
import DesignKit
import ProcessesCore
import SwiftUI

/// Running programs of the current tab, or the search results across all of them.
struct ProgramList: View {
    let model: ProcessesModel

    var body: some View {
        let sections = model.sections
        if sections.isEmpty {
            EmptyState(model.query.isEmpty ? "Nothing runs here." : "No match for “\(model.query)”.")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(sections) { section in
                            SectionTitle(section.title) {
                                if section.id == sections.first?.id {
                                    SortKeys([(.name, "Name"), (.load, "Load"), (.memory, "Memory")], selection: model.order) { model.sort(by: $0) }
                                }
                            }
                            ForEach(section.programs) { program in
                                ProgramRow(program: program, load: model.loads[program.id], isBusy: model.busy.contains(program.id), isHung: model.hung.contains(program.id),
                                           diagnosis: model.diagnoses[program.id], isTicked: model.selection.contains(program.id), isCursor: model.cursor == program.id) {
                                    model.toggle(program, extending: NSEvent.modifierFlags.contains(.shift))
                                }
                                    .modifier(Ways(model: model, id: program.id, name: program.name))
                                    .id(program.id)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                }
                .onHover { model.isPointed = $0 }
                .onChange(of: model.cursor) { _, cursor in
                    if let cursor { proxy.scrollTo(cursor) }
                }
                // Somebody led here: the program it is about may be far down.
                .onAppear { if let cursor = model.cursor { proxy.scrollTo(cursor) } }
            }
        }
    }
}

/// Programs the user has banned, with the way back.
struct BlockedList: View {
    let model: ProcessesModel

    var body: some View {
        let rules = model.visibleRules
        if rules.isEmpty {
            EmptyState(model.rules.isEmpty ? "" : "No match for “\(model.query)”.")
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rules) { rule in
                        BlockedRow(rule: rule, isRunning: model.isRunning(rule), diagnosis: model.diagnoses[rule.id],
                                   hasRoot: model.hasRoot, uninstall: model.wayOut(rule.id)) { model.unblock(rule) }
                            .modifier(Ways(model: model, id: rule.id, name: rule.name))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
        }
    }
}

/// Programs that were force quit and are not back yet, each with the way back.
struct EndedList: View {
    let model: ProcessesModel

    var body: some View {
        let entries = model.visibleEnded
        if entries.isEmpty {
            EmptyState(model.ended.isEmpty ? "" : "No match for “\(model.query)”.")
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(entries) { entry in
                        EndedRow(entry: entry, refused: model.failures[entry.id] ?? [], isBusy: model.isBusy) { model.startAgain([entry]) }
                            .modifier(Ways(model: model, id: entry.id, name: entry.name))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
        }
    }
}

/// Where else a program can be looked at, with a right click on its row.
private struct Ways: ViewModifier {
    let model: ProcessesModel
    let id: Program.ID
    let name: String

    func body(content: Content) -> some View {
        content.contextMenu {
            Button("Show in Finder") { model.reveal(id) }
            if let uninstall = model.wayOut(id) { Button("Uninstall \(name)…", action: uninstall) }
        }
    }
}

private struct EndedRow: View {
    let entry: Ended
    /// Jobs that did not load at the last try.
    let refused: [Refusal]
    let isBusy: Bool
    let start: () -> Void

    var body: some View {
        ListRow(title: entry.name, detail: detail, detailTint: refused.isEmpty ? Theme.tertiary : Theme.accent, detailLines: refused.isEmpty ? 1 : 2) {
            FileIcon(entry.id)
        } trailing: {
            PillButton("Start again", action: start).disabled(isBusy).accessibilityLabel("Start \(entry.name) again")
        }
        .help(entry.jobs.isEmpty ? "Opens it again" : "Loads " + entry.order.map(\.service.label).joined(separator: ", ") + ", then opens it")
    }

    private var detail: String {
        if let first = refused.first {
            return "\(first.label) \(first.explanation)" + (refused.count > 1 ? ", and \(refused.count - 1) more" : "")
        }
        return "Ended \(entry.at.formatted(date: .omitted, time: .shortened)) · " + ProcessesModel.summary(of: entry)
    }
}

private struct ProgramRow: View {
    let program: Program
    /// What it takes of the Mac, if that may be read.
    let load: Load?
    let isBusy: Bool
    let isHung: Bool
    let diagnosis: ProcessesModel.Diagnosis?
    let isTicked: Bool
    let isCursor: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ListRow(title: program.name, detail: detail, detailTint: isHung ? Theme.accent : Theme.tertiary, isLit: isTicked || isCursor) {
                FileIcon(program.id)
            } trailing: {
                // What cannot be ended says so up front, instead of failing again on every try.
                if let diagnosis {
                    Tag("protected").help(diagnosis.explanation)
                } else if program.isSystemExtension {
                    Tag("extension").help("A system extension. macOS restarts it; switch it off under Login Items & Extensions.")
                }
                if program.runsAsRoot { Tag("root") }
                if let load { figures(load) }
                Tick(isOn: isTicked, isLocked: program.isProtected)
            }
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.accent.opacity(isCursor ? 0.7 : 0), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(program.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([program.name, detail] + [load?.effort.map { "\($0) of a core" }, load?.weight].compactMap { $0 }).joined(separator: ", "))
        .accessibilityAddTraits(isTicked ? [.isButton, .isSelected] : .isButton)
    }

    /// The load above the memory, one column down the whole list.
    private func figures(_ load: Load) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(load.effort ?? " ").font(.system(size: 13, weight: isBusy ? .semibold : .regular).monospacedDigit()).foregroundStyle(isBusy ? Theme.accent : Theme.secondary)
                .help("How much of a processor core it takes")
            Text(load.weight ?? " ").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.tertiary)
                .help("How much memory it takes")
        }
        .lineLimit(1)
        .fixedSize()
    }

    /// Process count, plus the folder for anything that does not live in an Applications folder.
    private var detail: String {
        let processes = program.processes.count == 1 ? "1 process" : "\(program.processes.count) processes"
        let count = isHung ? "Not responding · " + processes : program.isFrozen ? "Frozen · " + processes : processes
        let folder = (program.id as NSString).deletingLastPathComponent
        guard program.kind != .app, !folder.hasSuffix("/Applications") else { return count }
        return count + " · " + (folder as NSString).abbreviatingWithTildeInPath
    }
}

private struct BlockedRow: View {
    let rule: BlockRule
    let isRunning: Bool
    let diagnosis: ProcessesModel.Diagnosis?
    let hasRoot: Bool
    /// Whoever keeps an app out for good may not need it at all.
    let uninstall: (@MainActor () -> Void)?
    let unblock: () -> Void

    var body: some View {
        ListRow(title: rule.name, detail: detail) {
            FileIcon(rule.id)
        } trailing: {
            if let uninstall { Orb("trash", label: "Uninstall \(rule.name)…", size: 28, fill: Theme.control, action: uninstall) }
            PillButton("Unblock", action: unblock).accessibilityLabel("Unblock \(rule.name)")
        }
        .help(diagnosis?.explanation ?? "")
    }

    private var detail: String {
        if let diagnosis { return diagnosis.label }
        if isRunning { return hasRoot ? "Still running" : "Still running: it needs root access" }
        // The year only matters for rules older than the current one.
        let isRecent = Calendar.current.isDate(rule.since, equalTo: Date(), toGranularity: .year)
        let since = " since " + rule.since.formatted(isRecent ? .dateTime.day().month() : .dateTime.month().year())
        switch rule.strikes {
        case 0: return "Blocked" + since
        case 1: return "Stopped once" + since
        default: return "Stopped \(rule.strikes) times" + since
        }
    }
}
