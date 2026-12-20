import AppKit
import Carbon.HIToolbox

/// A key combination that works in every app.
struct Shortcut: Codable, Equatable {
    let keyCode: UInt32
    /// Modifier keys in Carbon's numbering, which is what the registration wants.
    let modifiers: UInt32
    /// How it is written, e.g. "⌥Space".
    let label: String

    /// Reads a combination out of a key press. Nil unless ⌘, ⌥ or ⌃ is held: a key by itself
    /// would be taken away from typing everywhere.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !flags.intersection([.command, .option, .control]).isEmpty else { return nil }
        var modifiers: UInt32 = 0, symbols = ""
        for (flag, carbon, symbol) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")]
        where flags.contains(flag) {
            modifiers |= UInt32(carbon)
            symbols += symbol
        }
        let named: [UInt16: String] = [49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 123: "←", 124: "→", 125: "↓", 126: "↑"]
        guard let key = named[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased(), !key.isEmpty else { return nil }
        keyCode = UInt32(event.keyCode)
        self.modifiers = modifiers
        label = symbols + key
    }
}

/// Registers one shortcut with macOS. This is the system's own mechanism for global shortcuts: it
/// needs no permission, sees no other key, and costs nothing until the shortcut is pressed.
@MainActor
final class Hotkey {
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    /// Replaces whatever was registered before. False if macOS does not give the shortcut away.
    func set(_ shortcut: Shortcut?) -> Bool {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
        guard let shortcut else { return true }
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let callback: EventHandlerUPP = { _, _, context in
                guard let context else { return noErr }
                let hotkey = Unmanaged<Hotkey>.fromOpaque(context).takeUnretainedValue()
                // Carbon delivers application events on the main thread.
                MainActor.assumeIsolated { hotkey.action() }
                return noErr
            }
            InstallEventHandler(GetApplicationEventTarget(), callback, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        // "FQTR": the signature tells this app's shortcuts from others in the same process.
        let identifier = EventHotKeyID(signature: 0x4651_5452, id: 1)
        return RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, identifier, GetApplicationEventTarget(), 0, &registration) == noErr
    }
}
