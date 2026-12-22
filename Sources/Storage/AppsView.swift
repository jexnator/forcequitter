import DesignKit
import StorageCore
import SwiftUI

/// The Apps page: every app that can go. A click opens one and shows what goes with it.
struct AppsView: View {
    let model: StorageModel

    var body: some View {
        let uninstaller = model.uninstaller, apps = uninstaller.listed
        VStack(spacing: 0) {
            OutcomeCard(bin: model.bin)
            if apps.isEmpty {
                EmptyState(uninstaller.apps.isEmpty ? "Reading the apps." : "No match for “\(uninstaller.search)”.")
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            SectionTitle("Sorted by") {
                                SortKeys([(.name, "Name"), (.size, "Size"), (.used, "Last opened")], selection: model.ground.settings.order) { uninstaller.sort(by: $0) }
                            }
                            ForEach(apps) { AppRow(model: model, app: $0) }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 14)
                    }
                    .onChange(of: uninstaller.chosen, initial: true) { if let chosen = uninstaller.chosen { scroller.scrollTo(chosen) } }
                }
            }
        }
    }
}

/// An app, and once it is picked, everything that would go with it.
private struct AppRow: View {
    let model: StorageModel
    let app: AppBundle

    private var uninstaller: Uninstaller { model.uninstaller }

    var body: some View {
        let isPicked = uninstaller.chosen == app.id
        VStack(alignment: .leading, spacing: 0) {
            Button { uninstaller.choose(app) } label: {
                ListRow(title: app.name, detail: detail, isLit: isPicked) {
                    FileIcon(app.url.path)
                } trailing: {
                    if let bytes = uninstaller.sizes[app.id] { Size(bytes: bytes, isLit: isPicked) }
                    UnfoldMark(isOpen: isPicked)
                }
            }
            .buttonStyle(.plain)
            .keyTarget(.rounded(14), activate: { uninstaller.choose(app) })
            .contextMenu { Button("Show in Finder") { model.ground.world.reveal(app.url) } }
            .accessibilityAddTraits(isPicked ? .isSelected : [])
            if isPicked { goodbye.padding(.leading, 51).padding(.trailing, 10).padding(.top, 2).padding(.bottom, 12) }
        }
    }

    /// When it was last opened is what helps to decide. macOS does not know that of every app.
    private var detail: String {
        uninstaller.opened[app.id].map { LastUse.opened($0).text(now: model.ground.world.now()) } ?? (app.version.isEmpty ? app.identifier : "Version \(app.version)")
    }

    /// What it left behind, each with its own tick, and the button that takes all of it away.
    private var goodbye: some View {
        VStack(alignment: .leading, spacing: 2) {
            if uninstaller.isLookingForLeftovers {
                Text("Looking through the Library.").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
            } else {
                if uninstaller.leftovers.isEmpty { Text("It left nothing in the Library.").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary) }
                ForEach(uninstaller.leftovers) { LeftoverRow(model: model, leftover: $0) }
                if uninstaller.isForeign {
                    Text("This app belongs to the whole Mac, so the Finder has to remove it: press ⌘⌫ there and enter your password.\(uninstaller.going.isEmpty ? "" : " What it left can go here after that.")")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                }
                HStack(spacing: 6) {
                    if uninstaller.isRunning(app) {
                        PillButton("Quit \(app.name)") { uninstaller.quit(app) }.help("An open app writes its files right back")
                    } else if uninstaller.isForeign {
                        PillButton("Show in Finder", isMain: true) { uninstaller.uninstall() }
                    } else {
                        PillButton("Uninstall, \(Bytes.text(uninstaller.bytes))", isMain: true) { uninstaller.uninstall() }.help("All of it goes to the Trash, and can be put back")
                    }
                }
                .padding(.top, 8)
            }
        }
    }
}

private struct LeftoverRow: View {
    let model: StorageModel
    let leftover: Leftover

    var body: some View {
        let uninstaller = model.uninstaller, goes = !leftover.isSystemWide && !uninstaller.kept.contains(leftover.id)
        if leftover.isSystemWide {
            // Not Storage's to remove, so there is no tick for it but the way to who can.
            line(goes) {
                Orb("arrow.up.forward", label: "Show in Finder", size: 22, fill: Theme.control) { model.ground.world.reveal(leftover.url) }.padding(.trailing, -1)
            }
            .help("It lies in the Library of the whole Mac. The Finder removes it with your password.")
        } else {
            Button { uninstaller.toggle(leftover) } label: { line(goes) { Tick(isOn: goes).scaleEffect(0.85) } }
                .buttonStyle(.plain)
                .keyTarget(.rounded(6), activate: { uninstaller.toggle(leftover) })
                .help(leftover.url.path)
                .contextMenu { Button("Show in Finder") { model.ground.world.reveal(leftover.url) } }
                .accessibilityLabel("\(leftover.url.lastPathComponent), \(leftover.place), \(goes ? "goes" : "stays")")
        }
    }

    private func line(_ goes: Bool, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(leftover.url.lastPathComponent).font(.system(size: 12)).foregroundStyle(goes ? Theme.primary : Theme.tertiary).truncationMode(.middle)
                Text(leftover.isSystemWide ? "\(leftover.place), Finder only" : leftover.place).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
            }
            .lineLimit(1)
            Spacer(minLength: 6)
            Text(Bytes.text(leftover.bytes)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.tertiary)
            trailing()
        }
        .frame(minHeight: 30)
        .contentShape(Rectangle())
    }
}
