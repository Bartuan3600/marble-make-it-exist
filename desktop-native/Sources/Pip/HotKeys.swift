import AppKit
import Carbon.HIToolbox

/// Global hotkeys through Carbon's RegisterEventHotKey. This needs no permission
/// (no event tap, no Input Monitoring). Keys are held only between `activate` and `deactivate`.
final class HotKeys {
    /// Called on the main thread. `pressed == false` is the key going up (for hold-to-speak later).
    var onKey: ((PillKey, _ pressed: Bool) -> Void)?
    /// Keys macOS refused the last time they were registered, with the OSStatus. Shown in Settings.
    private(set) var failures: [PillKey: OSStatus] = [:]
    private(set) var isActive = false

    private var refs: [PillKey: EventHotKeyRef] = [:]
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

    /// Registers every pill key. Returns the ones that failed (also kept in `failures`).
    @discardableResult
    func activate() -> [PillKey: OSStatus] {
        guard !isActive else { return failures }
        isActive = true
        failures = [:]
        for key in PillKey.allCases {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: key.rawValue)
            let status = RegisterEventHotKey(key.keyCode, key.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[key] = ref
            } else {
                failures[key] = status
            }
        }
        return failures
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs = [:]
    }

    deinit {
        deactivate()
        if let handler { RemoveEventHandler(handler) }
    }
}
