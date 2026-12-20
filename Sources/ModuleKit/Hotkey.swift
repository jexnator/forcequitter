import AppKit
import Carbon.HIToolbox

/// A key combination that works in every app.
public struct Shortcut: Codable, Equatable, Sendable {
    public let keyCode: UInt32
    /// Modifier keys in Carbon's numbering, which is what the registration wants.
    public let modifiers: UInt32
    /// How it is written, e.g. "⌥Space".
    public let label: String

    public init(keyCode: UInt32, modifiers: UInt32, label: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.label = label
    }

    /// ⇧⌘ and a letter key, by the key's position on the keyboard, with ⌃ or ⌥ on top if asked for.
    public static func shiftCommand(_ keyCode: Int, _ letter: String, control: Bool = false, option: Bool = false) -> Shortcut {
        Shortcut(keyCode: UInt32(keyCode), modifiers: UInt32(cmdKey | shiftKey | (control ? controlKey : 0) | (option ? optionKey : 0)),
                 label: (control ? "⌃" : "") + (option ? "⌥" : "") + "⇧⌘" + letter)
    }

    /// ⌃⌥ and a key, by the key's position on the keyboard, with ⌘ on top if asked for.
    public static func controlOption(_ keyCode: Int, _ key: String, command: Bool = false) -> Shortcut {
        Shortcut(keyCode: UInt32(keyCode), modifiers: UInt32(controlKey | optionKey | (command ? cmdKey : 0)), label: "⌃⌥" + (command ? "⌘" : "") + key)
    }

    /// Reads a combination out of a key press. Nil unless ⌘, ⌥ or ⌃ is held: a key by itself
    /// would be taken away from typing everywhere.
    public init?(_ event: NSEvent) {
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
public final class Hotkey {
    private static var count: UInt32 = 0

    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void
    /// Tells this shortcut from the others the app has registered: every press reaches every
    /// handler, and each one acts on its own only.
    private let number: UInt32

    public init(action: @escaping @MainActor () -> Void) {
        self.action = action
        Self.count += 1
        number = Self.count
    }

    /// Replaces whatever was registered before. False if macOS does not give the shortcut away.
    @discardableResult
    public func set(_ shortcut: Shortcut?) -> Bool {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
        guard let shortcut else {
            if let handler { RemoveEventHandler(handler) }
            handler = nil
            return true
        }
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let callback: EventHandlerUPP = { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                var pressed = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &pressed) == noErr else { return OSStatus(eventNotHandledErr) }
                let hotkey = Unmanaged<Hotkey>.fromOpaque(context).takeUnretainedValue()
                // Carbon delivers application events on the main thread.
                return MainActor.assumeIsolated {
                    guard pressed.id == hotkey.number else { return OSStatus(eventNotHandledErr) }
                    hotkey.action()
                    return noErr
                }
            }
            InstallEventHandler(GetApplicationEventTarget(), callback, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        // "FQTR": the signature tells this app's shortcuts from others in the same process.
        let identifier = EventHotKeyID(signature: 0x4651_5452, id: number)
        return RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, identifier, GetApplicationEventTarget(), 0, &registration) == noErr
    }
}
