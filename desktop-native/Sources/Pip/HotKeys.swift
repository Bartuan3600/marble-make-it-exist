import AppKit
import Carbon.HIToolbox

/// Global hotkeys through Carbon's RegisterEventHotKey. This needs no permission
/// (no event tap, no Input Monitoring). Keys are held only between `activate` and `deactivate`.
/// Carbon sends "pressed" once per press (no key repeat) and "released" when the key goes up.
final class HotKeys {
    /// Called on the main thread. `pressed == false` is the key going up (the talk key is held).
    var onKey: ((PillKey, _ pressed: Bool) -> Void)?
    /// Keys macOS refused the last time they were registered, with the OSStatus. Shown in Settings.
    private(set) var failures: [PillKey: OSStatus] = [:]
    private(set) var isActive = false

    private var refs: [PillKey: EventHotKeyRef] = [:]
    /// Control-Escape beside plain Escape, so the usual wave-off key keeps working.
    private var extraRefs: [EventHotKeyRef] = []
    private var wanted: [PillKey] = []
    private var plainEscape = false
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x50495021   // "PIP!"

    init() {
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == HotKeys.signature, let key = PillKey(rawValue: id.id) else {
                return OSStatus(eventNotHandledErr)
            }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let keys = Unmanaged<HotKeys>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { keys.onKey?(key, pressed) }
            return noErr
        }, types.count, &types, me, &handler)
    }

    /// Registers these pill keys. Returns the ones that failed (also kept in `failures`).
    /// Asking again for the same keys does nothing; a different set replaces the old one.
    @discardableResult
    func activate(_ keys: [PillKey] = PillKey.basic, plainEscape: Bool = false) -> [PillKey: OSStatus] {
        if isActive {
            guard keys != wanted || plainEscape != self.plainEscape else { return failures }
            deactivate()
        }
        self.plainEscape = plainEscape
        isActive = true
        wanted = keys
        failures = [:]
        for key in keys {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: key.rawValue)
            let modifiers = plainEscape && key == .waveOff ? 0 : key.modifiers
            let status = RegisterEventHotKey(key.keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[key] = ref
            } else {
                failures[key] = status
            }
            if plainEscape, key == .waveOff {
                var extra: EventHotKeyRef?
                if RegisterEventHotKey(key.keyCode, key.modifiers, id, GetApplicationEventTarget(), 0, &extra) == noErr,
                   let extra {
                    extraRefs.append(extra)
                }
            }
        }
        return failures
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        wanted = []
        for ref in refs.values { UnregisterEventHotKey(ref) }
        for ref in extraRefs { UnregisterEventHotKey(ref) }
        refs = [:]
        extraRefs = []
    }

    deinit {
        deactivate()
        if let handler { RemoveEventHandler(handler) }
    }
}
