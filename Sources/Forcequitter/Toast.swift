import AppKit
import DesignKit
import ModuleKit
import SwiftUI

/// A headline for whoever is not looking at the panel, such as someone who just pressed a
/// shortcut in another app: a small card that drops out of the status item, says its line, offers
/// at most one thing and goes by itself. It never takes the keyboard.
@MainActor
final class Toast {
    /// What it says right now; nil while it is not there.
    private(set) var headline: Headline?
    private var window: NSPanel?
    private var expiry: DispatchWorkItem?

    /// - Parameters:
    ///   - spot: The middle of its upper edge, right below the status item.
    ///   - area: Where it has to stay inside.
    func show(_ headline: Headline, at spot: CGPoint, in area: CGRect) {
        self.headline = headline
        let host = NSHostingView(rootView: ToastView(headline: headline) { [weak self] in self?.close() })
        let size = host.fittingSize
        let rest = CGRect(x: min(max(spot.x - size.width / 2, area.minX), area.maxX - size.width).rounded(), y: (spot.y - size.height).rounded(),
                          width: size.width, height: size.height)
        // One that is there already only changes its words.
        let isNew = window == nil, window = window ?? Self.make()
        self.window = window
        host.sizingOptions = []
        window.contentView = host
        if isNew, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.setFrame(rest.offsetBy(dx: 0, dy: 8), display: true)
            window.alphaValue = 0
            window.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0.18
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().setFrame(rest, display: true)
                window.animator().alphaValue = 1
            }
        } else {
            window.setFrame(rest, display: true)
            window.orderFrontRegardless()
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: [headline.title, headline.detail].compactMap { $0 }.joined(separator: " "), .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        expire(in: headline.time)
    }

    func close() {
        expiry?.cancel()
        expiry = nil
        headline = nil
        window?.orderOut(nil)
        window?.contentView = nil
        // Closing, not just hiding, gives the window back to the window server.
        window?.close()
        window = nil
    }

    private func expire(in seconds: TimeInterval) {
        expiry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                // Not from under the pointer: somebody is reading it or on the way to its button.
                if window.frame.contains(NSEvent.mouseLocation) { self.expire(in: 1) } else { self.close() }
            }
        }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private static func make() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .statusBar
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        return window
    }
}

struct ToastView: View {
    let headline: Headline
    let close: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 11) {
            Mark().frame(width: 20, height: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(headline.title).font(.system(size: 13, weight: .medium)).foregroundStyle(headline.isAlert ? Theme.accent : Theme.primary)
                    .lineLimit(1).truncationMode(.middle)
                if let detail = headline.detail, !detail.isEmpty {
                    Text(detail.holdingUnits).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 270, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            if let offer = headline.offer {
                PillButton(offer.title) {
                    close()
                    offer.run()
                }
                .padding(.leading, 4)
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, headline.offer == nil ? 16 : 11)
        .padding(.vertical, 10)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .fontDesign(.rounded)
        .accessibilityElement(children: .contain)
    }
}
