import AppKit
import CaptureCore
import DesignKit
import SwiftUI

/// What stands in the corner for a few seconds after a capture was copied or saved: the picture
/// itself, a word that says what became of it, and one thing that can still be done with it.
struct Slip {
    let shot: Shot
    /// "Copied" or "Saved".
    let title: String
    /// What can still be done, and how the button for it is called.
    let offer: (title: String, run: @MainActor () -> Void)?
}

/// Shows a slip. The picture comes in large from the middle of the display and draws back into
/// the lower right corner, which says more plainly than a word that it went somewhere.
@MainActor
enum SlipWindow {
    /// - Returns: What takes the slip away again.
    static func show(_ slip: Slip) -> @MainActor () -> Void {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return {} }
        let size = size(of: slip.shot), area = screen.visibleFrame
        let rest = CGRect(x: area.maxX - size.width - 18, y: area.minY + 18, width: size.width, height: size.height)
        let panel = NSPanel(contentRect: rest, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let close: @MainActor () -> Void = { [weak panel] in
            panel?.orderOut(nil)
            panel?.contentView = nil
            panel?.close()
        }
        let host = NSHostingView(rootView: SlipView(slip: slip, close: close))
        host.sizingOptions = []
        panel.contentView = host
        // Whoever asked macOS for less motion gets the slip where it rests, at once.
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderFrontRegardless()
        } else {
            let grown = CGSize(width: size.width * 2.2, height: size.height * 2.2)
            panel.setFrame(CGRect(x: area.midX - grown.width / 2, y: area.midY - grown.height / 2, width: grown.width, height: grown.height), display: true)
            panel.alphaValue = 0.7
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0.38
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(rest, display: true)
                panel.animator().alphaValue = 1
            }
        }
        return close
    }

    #if DEBUG
    /// Shows a slip on the real display for a moment and says where it came to rest:
    /// `Forcequitter --check-slip`, in a debug build, which has a picture to show.
    static func check() -> String {
        guard let image = CapturePreview.sample(width: 320, height: 200) else { return "No picture to show." }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let close = show(Slip(shot: Shot(image: image, scale: 2), title: "Copied", offer: ("Save…", {})))
        defer { close() }
        guard let panel = NSApp.windows.first(where: { !before.contains(ObjectIdentifier($0)) }), let area = panel.screen?.visibleFrame else { return "The slip did not come up." }
        let start = panel.frame
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let rest = panel.frame
        return ["Slip came in at \(Int(start.width)) × \(Int(start.height)), middle of the display: \(abs(start.midX - area.midX) < 1 && abs(start.midY - area.midY) < 1 ? "yes" : "no")",
                "Slip rests at \(Int(rest.width)) × \(Int(rest.height)), \(Int(area.maxX - rest.maxX)) from the right edge and \(Int(rest.minY - area.minY)) from the lower edge",
                "Visible: \(panel.isVisible ? "yes" : "no"), takes the keyboard: \(panel.isKeyWindow ? "yes" : "no")"].joined(separator: "\n") + "\n"
    }
    #endif

    /// As wide as a slip is, and as high as the picture then needs, within limits.
    static func size(of shot: Shot) -> CGSize {
        let width: CGFloat = 232, ratio = CGFloat(shot.image.height) / CGFloat(max(shot.image.width, 1))
        return CGSize(width: width, height: min(max((width * ratio).rounded(), 70), 170) + SlipView.bar)
    }
}

struct SlipView: View {
    let slip: Slip
    let close: @MainActor () -> Void

    static let bar: CGFloat = 40

    var body: some View {
        VStack(spacing: 0) {
            Image(decorative: slip.shot.image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.frame)
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                Text(slip.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.primary).lineLimit(1)
                Spacer(minLength: 6)
                if let offer = slip.offer {
                    PillButton(offer.title) {
                        close()
                        offer.run()
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.bar)
            .background(Theme.canvas)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .fontDesign(.rounded)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Capture, \(slip.title.lowercased())")
    }
}
