import Carbon
import TeleprompterCore

/// One process-wide hotkey via Carbon `RegisterEventHotKey`, which needs no
/// Accessibility permission. The action runs on the main actor.
@MainActor
final class GlobalHotkey {
    private var ref: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    /// Read by the C callback, which cannot capture context.
    nonisolated(unsafe) private static var action: (@MainActor () -> Void)?
    private static let signature = OSType(0x5450_5254)   // 'TPRT'

    /// Returns the OSStatus error when the combination is taken or invalid.
    func register(_ spec: HotkeySpec, action: @escaping @MainActor () -> Void) -> OSStatus {
        unregister()
        Self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard err == noErr, id.signature == GlobalHotkey.signature else { return OSStatus(eventNotHandledErr) }
            Task { @MainActor in GlobalHotkey.action?() }
            return noErr
        }, 1, &type, nil, &handlerRef)
        guard installed == noErr else { unregister(); return installed }
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(spec.keyCode, spec.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { unregister() }
        return status
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        ref = nil
        handlerRef = nil
        Self.action = nil
    }
}
