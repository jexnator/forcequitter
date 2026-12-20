import AppKit
import DesignKit
import ModuleKit
import SwiftUI

/// Keyboard and trackpad locked, for wiping them. Every key, click, scroll and gesture is taken
/// before any app sees it. The pointer still moves, which shows the Mac is alive.
///
/// There are three ways out, and none of them needs a working keyboard layout or a click: both
/// Command keys held down, the clock, and the end of the app, which takes the lock with it.
@MainActor
final class CleanMode {
    /// After this many seconds the lock opens by itself.
    static let limit: TimeInterval = 90
    /// How long both Command keys have to be held.
    static let holdTime: TimeInterval = 1.2

    private let context: ModuleContext
    private let onEnd: @MainActor () -> Void
    private var tap: Hold?
    private var deadline: Hold?
    private var holding: Hold?
    private var covers: [NSWindow] = []

    /// Nil if macOS does not hand over the input events.
    init?(context: ModuleContext, until: Date, onEnd: @escaping @MainActor () -> Void) {
        self.context = context
        self.onEnd = onEnd
        guard let tap = context.tap(Self.everything, "Locks keyboard and trackpad", handler: { [weak self] event in
            self?.took(event)
            return true
        }) else { return nil }
        self.tap = tap
        deadline = context.after(Self.limit) { [weak self] in self?.end() }
        covers = NSScreen.screens.map { Self.cover($0, until: until) }
    }

    func end() {
        guard tap != nil else { return }
        tap?.release()
        tap = nil
        deadline?.release()
        holding?.release()
        covers.forEach { $0.orderOut(nil) }
        covers = []
        onEnd()
    }

    private func took(_ event: CGEvent) {
        guard event.type == .flagsChanged else { return }
        if Self.wantsOut(event.flags.rawValue) {
            if holding == nil { holding = context.after(Self.holdTime) { [weak self] in self?.end() } }
        } else {
            holding?.release()
            holding = nil
        }
    }

    /// True while the left and the right Command key are both down. The two have bits of their
    /// own in the event's flags, below the one that says "a Command key".
    static func wantsOut(_ flags: UInt64) -> Bool {
        flags & 0x18 == 0x18
    }

    /// Keys, buttons, wheel, media keys and trackpad gestures. Plain pointer movement is left out.
    private static let everything: CGEventMask = {
        let kinds: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        // 14 carries the media keys; 18 to 20 and 29 to 32 are rotate, begin, end, gesture, magnify, swipe and smart zoom.
        return (kinds.map(\.rawValue) + [14, 18, 19, 20, 29, 30, 31, 32]).reduce(0) { $0 | CGEventMask(1) << CGEventMask($1) }
    }()

    private static func cover(_ screen: NSScreen, until: Date) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = NSColor.black.withAlphaComponent(0.82)
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = NSHostingView(rootView: Sign(until: until))
        window.orderFrontRegardless()
        return window
    }

    private struct Sign: View {
        let until: Date

        var body: some View {
            VStack(spacing: 14) {
                Mark().frame(width: 56, height: 56)
                Text("Keyboard and trackpad are locked.").font(.system(size: 30, weight: .light, design: .rounded)).foregroundStyle(.white)
                Text("Hold both ⌘ keys to unlock. Unlocks by itself at \(until.formatted(date: .omitted, time: .standard)).")
                    .font(.system(size: 15, design: .rounded)).foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
