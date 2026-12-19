import Carbon.HIToolbox

/// Registers ClipCut's global shortcuts with the system while the app runs. Carbon hot keys
/// need no Accessibility or Input Monitoring permission and work in the sandbox.
///
/// The event handler holds this object unretained, so it must live until `unregister()`;
/// the app delegate keeps it for the life of the app.
@MainActor
final class GlobalHotKeys {
    private let onPress: (ToolbarShortcut) -> Void
    private var handler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []

    init(onPress: @escaping (ToolbarShortcut) -> Void) {
        self.onPress = onPress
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
                guard status == noErr, id.signature == GlobalHotKeys.signature, let context,
                    let shortcut = ToolbarShortcut(rawValue: id.id)
                else { return OSStatus(eventNotHandledErr) }
                // The application event target delivers on the main thread.
                MainActor.assumeIsolated {
                    Unmanaged<GlobalHotKeys>.fromOpaque(context).takeUnretainedValue().onPress(shortcut)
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
        hotKeys.forEach { UnregisterEventHotKey($0) }
        hotKeys.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    /// 'ClCt'
    nonisolated static let signature: OSType = 0x436C_4374
    private static let keyCodes: [Character: UInt32] = ["1": UInt32(kVK_ANSI_1), "2": UInt32(kVK_ANSI_2)]
}
