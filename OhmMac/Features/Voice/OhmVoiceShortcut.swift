import AppKit
import Carbon.HIToolbox

/// The keys that start a dictation in any app.
struct OhmVoiceShortcut: Codable, Hashable, Sendable {
    // MARK: - Static Variables

    static let optionSpace = OhmVoiceShortcut(
        keyCode: UInt32(kVK_Space), modifiers: .option, title: "⌥" + String(localized: "Space"))
    static let escape = OhmVoiceShortcut(keyCode: UInt32(kVK_Escape), modifiers: [], title: "⎋")

    // MARK: - Variables

    let keyCode: UInt32
    let modifiers: ShortcutModifiers
    let title: String

    fileprivate var carbonModifiers: UInt32 {
        let keys: [(ShortcutModifiers, Int)] = [
            (.command, cmdKey), (.option, optionKey), (.control, controlKey), (.shift, shiftKey),
        ]
        return keys.reduce(0) { modifiers.contains($1.0) ? $0 | UInt32($1.1) : $0 }
    }

    // MARK: - Initializers

    init(keyCode: UInt32, modifiers: ShortcutModifiers, title: String) {
        (self.keyCode, self.modifiers, self.title) = (keyCode, modifiers, title)
    }

    /// Nil for keys that would take a letter away from every app.
    init?(event: NSEvent) {
        guard let shortcut = BrowserShortcut(event: event), shortcut.isValid, shortcut.modifiers != .shift else {
            return nil
        }
        self.init(keyCode: UInt32(event.keyCode), modifiers: shortcut.modifiers, title: shortcut.displayString)
    }
}

/// A shortcut macOS gives to Ohm alone, whichever app is in front, for as long as this exists.
///
/// The app in front never sees the keys, where an event monitor would let Option-Space type a space over the person's
/// selection. It needs no permission, and nothing runs until the keys are pressed.
@MainActor
final class OhmVoiceHotKey {
    // MARK: - Static Variables

    private static let signature: OSType = 0x4F48_5643
    private static var lastID: UInt32 = 0

    // MARK: - Variables

    private let id: UInt32
    private let pressed: @MainActor () -> Void
    private let released: @MainActor () -> Void
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?

    // MARK: - Initializers

    /// Nil when macOS keeps the keys for something else.
    init?(
        _ shortcut: OhmVoiceShortcut, pressed: @escaping @MainActor () -> Void,
        released: @escaping @MainActor () -> Void = {}
    ) {
        Self.lastID += 1
        (id, self.pressed, self.released) = (Self.lastID, pressed, released)
        let events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let heard: EventHandlerUPP = { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var found = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                MemoryLayout<EventHotKeyID>.size, nil, &found)
            guard status == noErr else { return status }
            let (id, isPress) = (found.id, GetEventKind(event) == UInt32(kEventHotKeyPressed))
            let hotKey = Unmanaged<OhmVoiceHotKey>.fromOpaque(context).takeUnretainedValue()
            // Carbon calls its handlers on the main thread.
            return MainActor.assumeIsolated { hotKey.hear(id, isPress: isPress) }
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard
            InstallEventHandler(GetApplicationEventTarget(), heard, events.count, events, context, &handler) == noErr,
            RegisterEventHotKey(
                shortcut.keyCode, shortcut.carbonModifiers, EventHotKeyID(signature: Self.signature, id: id),
                GetApplicationEventTarget(), 0, &key) == noErr
        else { return nil }
    }

    isolated deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }

    // MARK: - Actions - Hearing

    private func hear(_ id: UInt32, isPress: Bool) -> OSStatus {
        guard id == self.id else { return OSStatus(eventNotHandledErr) }
        // The handler is this object's own, which what it does may let go of.
        let act = isPress ? pressed : released
        Task { act() }
        return noErr
    }
}
