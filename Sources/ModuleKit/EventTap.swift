import CoreGraphics

/// A hook in the stream of input events, to take over a key or to lock the keyboard. It only sees
/// the kinds of events it was created for, and it lives on the main run loop.
@MainActor
final class EventTap {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private let handler: @MainActor (CGEvent) -> Bool

    /// Nil if macOS does not allow the tap, which is the case until the user has granted the app
    /// the Accessibility permission.
    /// - Parameter handler: Returns true to swallow the event.
    init?(_ events: CGEventMask, handler: @escaping @MainActor (CGEvent) -> Bool) {
        self.handler = handler
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<EventTap>.fromOpaque(context).takeUnretainedValue()
            // The tap's source sits on the main run loop, so this runs on the main thread.
            nonisolated(unsafe) let event = event
            let swallow = MainActor.assumeIsolated { tap.receive(type, event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: events,
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        // macOS switches a tap off when it was slow once, or while a password is typed. Back on it goes.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        return handler(event)
    }

    func stop() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(port)
        self.port = nil
        source = nil
    }
}
