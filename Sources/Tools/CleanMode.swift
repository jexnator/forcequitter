import AppKit
import DesignKit
import ModuleKit
import Observation
import SwiftUI

/// Keyboard and trackpad locked, for wiping them. Every key, click, scroll and gesture is taken
/// before any app sees it, and the black screen shows every smudge. The pointer still moves,
/// which shows that the Mac is alive.
///
/// There are three ways out, and none of them needs a click: both Command keys held down, a
/// minute without a touch, and the end of the app, which takes the lock with it.
@MainActor
final class CleanMode {
    /// It opens by itself this long after the last touch, and so never under the cloth of
    /// somebody who is still wiping.
    static let rest: TimeInterval = 60
    /// How long both Command keys have to be held.
    static let holdTime: TimeInterval = 2

    /// Which keys are down, as far as the way out is concerned. A cloth presses many at once, a
    /// hand that wants out only these two.
    struct Grip: Equatable {
        private(set) var left = false
        private(set) var right = false
        /// Another key went down meanwhile. It takes letting go of both to start over.
        private var isSpoiled = false

        var isHeld: Bool { left && right && !isSpoiled }

        /// - Parameter flags: Those of a key event. Each Command key has a bit of its own in
        ///   them, below the one that says "a Command key".
        mutating func modifiers(_ flags: UInt64) {
            left = flags & 0x08 != 0
            right = flags & 0x10 != 0
            if !left, !right { isSpoiled = false }
        }

        mutating func otherKey() {
            isSpoiled = left || right
        }
    }

    /// What the sign on the screen shows.
    @MainActor @Observable final class Lock {
        var grip = Grip()
        /// When it opens by itself if nothing is touched until then.
        var opens = Date(timeIntervalSinceNow: rest)
    }

    private let context: ModuleContext
    private let onEnd: @MainActor () -> Void
    private let lock = Lock()
    private var tap: Hold?
    private var resting: Hold?
    private var holding: Hold?
    private var covers: [NSWindow] = []

    /// Nil if macOS does not hand over the input events.
    init?(context: ModuleContext, onEnd: @escaping @MainActor () -> Void) {
        self.context = context
        self.onEnd = onEnd
        guard let tap = context.tap(Self.everything, "Locks keyboard and trackpad", handler: { [weak self] event in
            self?.took(event)
            return true
        }) else { return nil }
        self.tap = tap
        startOver()
        covers = NSScreen.screens.map { Self.cover($0, lock) }
    }

    func end() {
        guard tap != nil else { return }
        tap?.release()
        tap = nil
        resting?.release()
        holding?.release()
        covers.forEach { $0.orderOut(nil) }
        covers = []
        onEnd()
    }

    private func took(_ event: CGEvent) {
        // A key that is held or stuck repeats itself. Nobody is wiping there.
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
        // Gestures come in by the hundred: counting from the last second is close enough.
        if lock.opens.timeIntervalSinceNow < Self.rest - 1 { startOver() }
        let wasHeld = lock.grip.isHeld
        switch event.type {
        case .flagsChanged: lock.grip.modifiers(event.flags.rawValue)
        case .keyDown: lock.grip.otherKey()
        default: return
        }
        guard lock.grip.isHeld != wasHeld else { return }
        holding?.release()
        holding = lock.grip.isHeld ? context.after(Self.holdTime) { [weak self] in self?.end() } : nil
    }

    /// The minute without a touch begins again.
    private func startOver() {
        lock.opens = Date(timeIntervalSinceNow: Self.rest)
        resting?.release()
        resting = context.after(Self.rest) { [weak self] in self?.end() }
    }

    /// Keys, buttons, wheel, media keys and trackpad gestures. Plain pointer movement is left out.
    private static let everything: CGEventMask = {
        let kinds: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        // 14 carries the media keys; 18 to 20 and 29 to 32 are rotate, begin, end, gesture, magnify, swipe and smart zoom.
        return (kinds.map(\.rawValue) + [14, 18, 19, 20, 29, 30, 31, 32]).reduce(0) { $0 | CGEventMask(1) << CGEventMask($1) }
    }()

    private static func cover(_ screen: NSScreen, _ lock: Lock) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .black
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = NSHostingView(rootView: Sign(lock: lock))
        window.orderFrontRegardless()
        return window
    }

    /// How to get out, and when it opens by itself.
    struct Sign: View {
        let lock: Lock

        var body: some View {
            VStack(spacing: 26) {
                Mark().frame(width: 54, height: 54)
                    .padding(30)
                    .overlay { ring }
                VStack(spacing: 8) {
                    Text("Wipe away.").font(Theme.display(34))
                    Text("Keyboard and trackpad are locked.").font(.system(size: 15)).foregroundStyle(.white.opacity(0.6))
                }
                HStack(spacing: 14) {
                    key(isDown: lock.grip.left)
                    Text("Hold both to unlock").font(.system(size: 15, weight: .medium))
                    key(isDown: lock.grip.right)
                }
                (Text("Opens by itself in ") + Text(timerInterval: Date.now...max(lock.opens, .now), countsDown: true))
                    .font(.system(size: 13).monospacedDigit()).foregroundStyle(.white.opacity(0.45))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .environment(\.colorScheme, .dark)
        }

        /// Fills while both keys are down. Full, the lock is open.
        private var ring: some View {
            ZStack {
                Circle().stroke(.white.opacity(0.12), lineWidth: 4)
                Circle().trim(from: 0, to: lock.grip.isHeld ? 1 : 0)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(lock.grip.isHeld ? .linear(duration: CleanMode.holdTime) : .easeOut(duration: 0.2), value: lock.grip.isHeld)
            }
        }

        private func key(isDown: Bool) -> some View {
            Text("⌘").font(.system(size: 18, weight: .medium))
                .foregroundStyle(isDown ? .black : .white)
                .frame(width: 58, height: 40)
                .background(isDown ? .white : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 1))
        }
    }
}
