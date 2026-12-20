import AppKit
import DesignKit
import ProcessesCore
import SwiftUI

/// Running programs of the current tab, or the search results across all of them.
struct ProgramList: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let sections = model.sections
        if sections.isEmpty {
            EmptyState(text: model.query.isEmpty ? "Nothing runs here." : "No match for “\(model.query)”.")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(sections) { section in
                            if let title = section.title { SectionTitle(title) }
                            ForEach(section.programs) { program in
                                ProgramRow(program: program, diagnosis: model.diagnoses[program.id],
                                           isTicked: model.selection.contains(program.id), isCursor: model.cursor == program.id) {
                                    model.toggle(program, extending: NSEvent.modifierFlags.contains(.shift))
                                }
                                    .id(program.id)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                }
                .onChange(of: model.cursor) { _, cursor in
                    if let cursor { proxy.scrollTo(cursor) }
                }
            }
        }
    }
}

/// Programs the user has banned, with the way back.
struct BlockedList: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let rules = model.visibleRules
        if rules.isEmpty {
            EmptyState(text: model.rules.isEmpty ? "" : "No match for “\(model.query)”.")
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rules) { rule in
                        BlockedRow(rule: rule, isRunning: model.isRunning(rule), diagnosis: model.diagnoses[rule.id],
                                   hasRoot: model.root == .on) { model.unblock(rule) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
        }
    }
}

private struct ProgramRow: View {
    let program: Program
    let diagnosis: AppModel.Diagnosis?
    let isTicked: Bool
    let isCursor: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Row(path: program.id, title: program.name, detail: detail, isLit: isTicked || isCursor) {
                // What cannot be ended says so up front, instead of failing again on every try.
                if let diagnosis {
                    Tag("protected").help(diagnosis.explanation)
                } else if program.isSystemExtension {
                    Tag("extension").help("A system extension. macOS restarts it; switch it off under Login Items & Extensions.")
                }
                if program.runsAsRoot { Tag("root") }
                Tick(isOn: isTicked, isLocked: program.isProtected)
            }
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.accent.opacity(isCursor ? 0.7 : 0), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(program.name), \(detail)")
        .accessibilityAddTraits(isTicked ? [.isButton, .isSelected] : .isButton)
    }

    /// Process count, plus the folder for anything that does not live in an Applications folder.
    private var detail: String {
        let count = program.processes.count == 1 ? "1 process" : "\(program.processes.count) processes"
        let folder = (program.id as NSString).deletingLastPathComponent
        guard program.kind != .app, !folder.hasSuffix("/Applications") else { return count }
        return count + " · " + (folder as NSString).abbreviatingWithTildeInPath
    }
}

private struct BlockedRow: View {
    let rule: BlockRule
    let isRunning: Bool
    let diagnosis: AppModel.Diagnosis?
    let hasRoot: Bool
    let unblock: () -> Void

    var body: some View {
        Row(path: rule.id, title: rule.name, detail: detail, isLit: false) {
            Button(action: unblock) {
                Text("Unblock")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.primary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Theme.control, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.rim, lineWidth: 1))
            }
            .buttonStyle(Pressable())
            .accessibilityLabel("Unblock \(rule.name)")
        }
        .help(diagnosis?.explanation ?? "")
    }

    private var detail: String {
        if let diagnosis { return diagnosis.label }
        if isRunning { return hasRoot ? "Still running" : "Still running: it needs root access" }
        // The year only matters for rules older than the current one.
        let isRecent = Calendar.current.isDate(rule.since, equalTo: Date(), toGranularity: .year)
        let since = "since " + rule.since.formatted(isRecent ? .dateTime.day().month() : .dateTime.month().year())
        switch rule.strikes {
        case 0: return "Blocked " + since
        case 1: return "Stopped once · " + since
        default: return "Stopped \(rule.strikes) times · " + since
        }
    }
}

/// Shared anatomy of a list row: icon, two lines of text, trailing controls.
private struct Row<Trailing: View>: View {
    let path: String
    let title: String
    let detail: String
    let isLit: Bool
    @ViewBuilder let trailing: Trailing

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 11) {
            Image(nsImage: Icons.icon(for: path))
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background(isLit || isHovered ? Theme.highlight : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

private struct SectionTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(Theme.tertiary)
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct EmptyState: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.display(17))
            .foregroundStyle(Theme.tertiary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
