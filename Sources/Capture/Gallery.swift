import CaptureCore
import DesignKit
import SwiftUI

/// The latest captures or recordings, three in a row: whoever looks for one knows it by its
/// looks, not by its date. A click unfolds what can be done with it, and each can be dragged
/// into another app as the file it is.
struct Gallery: View {
    let model: CaptureModel
    let items: [CaptureItem]

    static let columns = 3
    /// The menu under a row, as something to scroll to.
    static let menu = "capture.menu"

    private struct Row: Identifiable {
        let items: ArraySlice<CaptureItem>
        var id: String { items.first?.id ?? "" }
    }

    var body: some View {
        let rows = stride(from: 0, to: items.count, by: Self.columns).map { Row(items: items[$0..<min($0 + Self.columns, items.count)]) }
        ForEach(rows) { row in
            HStack(alignment: .top, spacing: 10) {
                ForEach(row.items) { item in
                    Tile(item: item, isPinned: model.isPinned(item), isPicked: model.unfolded == item.url, onPick: { pick(item) }) {
                        if item.isMovie {
                            PillButton("Play", symbol: "play.fill") { model.play(item) }
                        } else {
                            PillButton("Copy") { model.copy(item) }
                        }
                    }
                }
                // A row that is not full keeps the size of its pictures.
                ForEach(row.items.count..<Self.columns, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            if let item = row.items.first(where: { $0.url == model.unfolded }) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.detail(item)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.tertiary).lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 4)
                    OptionMenu(options(for: item), columns: 2)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                .id(Self.menu)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    /// A second click folds the menu again.
    private func pick(_ item: CaptureItem?) {
        withAnimation(.easeOut(duration: 0.15)) { model.unfolded = model.unfolded == item?.url ? nil : item?.url }
    }

    private func options(for item: CaptureItem) -> [Option] {
        let show = Option("Show in Finder", symbol: "folder", note: item.url.deletingLastPathComponent().lastPathComponent) { model.reveal(item) }
        let trash = Option("Move to Trash", symbol: "trash", isGrave: true) { pick(nil); model.trash(item) }
        if item.isMovie {
            return [Option("Play", symbol: "play") { model.play(item) },
                    Option("Copy file", symbol: "doc.on.doc", help: "Paste it into a folder, a mail or a chat") { model.copyFile(item) }, show, trash]
        }
        let isPinned = model.isPinned(item)
        return [Option("Copy", symbol: "doc.on.doc") { model.copy(item) },
                Option("Copy its text", symbol: "text.viewfinder") { model.copyText(of: item) },
                Option("Edit", symbol: "pencil.tip.crop.circle") { model.edit(item) },
                Option(isPinned ? "Take down" : "Pin on screen", symbol: isPinned ? "pin.slash" : "pin") { model.togglePin(item) }, show, trash]
    }

    /// Its name and how large it is: pixels for a picture, minutes for a recording, bytes for both.
    static func detail(_ item: CaptureItem) -> String {
        var parts = [item.url.deletingPathExtension().lastPathComponent]
        if let pixels = item.facts?.pixels { parts.append("\(Int(pixels.width)) × \(Int(pixels.height))") }
        if let seconds = item.facts?.seconds { parts.append(Movie.clock(seconds)) }
        if let bytes = item.facts?.bytes { parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
        return parts.joined(separator: " · ")
    }

    /// When it was made, the way one says it: "Today, 15:50", "Yesterday, 09:12",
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
}

/// One capture or recording: its picture, when it was made, and what is done with it most while
/// the pointer is on it.
private struct Tile<Quick: View>: View {
    let item: CaptureItem
    let isPinned: Bool
    let isPicked: Bool
    let onPick: () -> Void
    @ViewBuilder let quick: Quick

    @State private var isHovered = false

    /// Three in a row are about 108 points wide: the shape of most displays and windows.
    private static var height: CGFloat { 68 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        VStack(alignment: .leading, spacing: 5) {
            picture
                .frame(maxWidth: .infinity)
                .frame(height: Self.height)
                .background(Theme.control)
                .clipShape(shape)
                .overlay { shape.strokeBorder(isPicked ? Theme.accent : Theme.hairline, lineWidth: isPicked ? 2 : 1) }
                .overlay(alignment: .topLeading) { if isPinned { badge(Image(systemName: "pin.fill")) } }
                .overlay(alignment: .bottomLeading) { if let seconds = item.facts?.seconds, !isHovered { badge(Text(Movie.clock(seconds)).monospacedDigit()) } }
                .overlay(alignment: .bottomTrailing) {
                    // On a ground of its own: what lies under it can be of any colour.
                    if isHovered { quick.background(Theme.canvas, in: Capsule(style: .circular)).padding(6) }
                }
            Text(Gallery.when(item.facts?.date)).font(.system(size: 11).monospacedDigit()).foregroundStyle(isPicked ? Theme.primary : Theme.tertiary)
                .lineLimit(1).padding(.leading, 2)
        }
        .contentShape(Rectangle())
        // Not a button: that would keep the drag to itself.
        .onTapGesture(perform: onPick)
        .onDrag { NSItemProvider(object: item.url as NSURL) }
        .onHover { isHovered = $0 }
        .help("Click for what can be done with it, or drag it into another app")
        .keyTarget(.rounded(13), activate: onPick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.isMovie ? "Recording" : "Capture"), \(Gallery.when(item.facts?.date))")
        .accessibilityHint("Shows what can be done with it")
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onPick)
    }

    /// Fills its place if that takes next to nothing off its edges. Any other shape is shown
    /// whole: a narrow strip is known by being a narrow strip.
    @ViewBuilder private var picture: some View {
        if let preview = item.preview {
            let shape = CGFloat(preview.width) / CGFloat(max(preview.height, 1))
            Image(decorative: preview, scale: 2).resizable().interpolation(.high).aspectRatio(contentMode: (1.4...1.8).contains(shape) ? .fill : .fit)
        } else {
            Text(Image(systemName: item.isMovie ? "film" : "photo")).font(.system(size: 17)).foregroundStyle(Theme.tertiary)
        }
    }

    private func badge(_ content: some View) -> some View {
        content.font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 6).frame(height: 17)
            .background(.black.opacity(0.62), in: Capsule(style: .circular))
            .padding(6)
    }
}
