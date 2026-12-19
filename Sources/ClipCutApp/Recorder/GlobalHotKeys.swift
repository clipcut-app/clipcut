import Carbon.HIToolbox

/// Registers ClipCut's global shortcuts with the system while the app runs. Carbon hot keys
/// need no Accessibility or Input Monitoring permission and work in the sandbox.
///
/// The event handler holds this object unretained, so it must live until `unregister()`;
/// the app delegate keeps it for the life of the app.
@MainActor
final class GlobalHotKeys {
    private let onPress: (ToolbarShortcut) -> Void
    /// Esc, while it is held.
    var onEscape: () -> Void = {}
    private var handler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    private var escape: EventHotKeyRef?

    init(onPress: @escaping (ToolbarShortcut) -> Void) {
        self.onPress = onPress
    }

    /// Takes Esc from every app while `held`, for the countdown, which never takes
    /// keyboard focus. Released as soon as the countdown ends, so Esc goes back to its app.
    func holdEscape(_ held: Bool) {
        if held, escape == nil, handler != nil {
            var hotKey: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: Self.escapeID)
            let status = RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &hotKey)
            if status == noErr { escape = hotKey }
        } else if !held, let escape {
            UnregisterEventHotKey(escape)
            self.escape = nil
        }
    }

    private func pressed(_ id: UInt32) {
        if id == Self.escapeID {
            onEscape()
        } else if let shortcut = ToolbarShortcut(rawValue: id) {
            onPress(shortcut)
        }
    }

    func register() {
        guard handler == nil else { return }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard status == noErr, id.signature == GlobalHotKeys.signature, let context
                else { return OSStatus(eventNotHandledErr) }
                let number = id.id
                // The application event target delivers on the main thread.
                MainActor.assumeIsolated {
                    Unmanaged<GlobalHotKeys>.fromOpaque(context).takeUnretainedValue().pressed(number)
                }
                return noErr
            }, 1, &pressed, context, &handler)
        // With no handler nothing would receive the keys, so leave them free for other apps.
        guard installed == noErr else {
            handler = nil
            return
        }

        for shortcut in ToolbarShortcut.allCases {
            guard let keyCode = Self.keyCodes[shortcut.number] else { continue }
            var hotKey: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: shortcut.rawValue)
            let status = RegisterEventHotKey(
                keyCode, UInt32(cmdKey | shiftKey), id, GetApplicationEventTarget(), 0, &hotKey)
            // Another app may hold the same keys; the toolbar and menu still work without them.
            if status == noErr, let hotKey { hotKeys.append(hotKey) }
        }
    }

    func unregister() {
        holdEscape(false)
        hotKeys.forEach { UnregisterEventHotKey($0) }
        hotKeys.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    /// 'ClCt'
    nonisolated static let signature: OSType = 0x436C_4374
    /// Out of the range of `ToolbarShortcut`'s numbers.
    private static let escapeID: UInt32 = 100
    private static let keyCodes: [Character: UInt32] = ["1": UInt32(kVK_ANSI_1), "2": UInt32(kVK_ANSI_2)]
}
