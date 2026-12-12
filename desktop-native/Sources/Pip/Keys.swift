import AppKit
import Carbon.HIToolbox

/// The pill's keys. This file is the one place to change them.
///
/// They are global hotkeys, registered only while an offer pill is on screen and removed the
/// moment it ends, so they never take a key from another app at any other time.
enum PillKey: UInt32, CaseIterable {
    case yes = 1        // do it
    case waveOff = 2    // send Eti away (the pill's × does the same); Stop while rows are being written
    case why = 3        // show or hide the short why card
    case speak = 4      // hold to talk to Eti, let go when done. Registered only while the pill offers the talk chip.

    /// The keys every pill with an offer or a run needs. `speak` comes on top when the mic can be used.
    static let basic: [PillKey] = [.yes, .waveOff, .why]

    /// Carbon virtual key code (a key position, not a character).
    var keyCode: UInt32 {
        switch self {
        case .yes: return UInt32(kVK_Return)
        case .waveOff: return UInt32(kVK_Escape)
        case .why: return KeyboardLayout.keyCode(producing: "/") ?? UInt32(kVK_ANSI_Slash)
        // Not Space: Control-Space switches the input source on Macs with two keyboard languages.
        case .speak: return KeyboardLayout.keyCode(producing: "T") ?? UInt32(kVK_ANSI_T)
        }
    }

    /// Carbon modifier mask. Control, because Control+Return / Escape / slash do not collide with typing.
    var modifiers: UInt32 { UInt32(controlKey) }

    /// What the pill and Settings show, e.g. "⌃⏎". For the why key this is the character the key
    /// really types on the current keyboard layout ("⌃/" on a US keyboard).
    var label: String {
        switch self {
        case .yes: return "⌃⏎"
        case .waveOff: return "⌃⎋"
        case .why: return "⌃" + (KeyboardLayout.character(for: keyCode) ?? "/")
        case .speak: return "⌃T"
        }
    }

    /// For VoiceOver and Settings.
    var spoken: String {
        switch self {
        case .yes: return "Control Return"
        case .waveOff: return "Control Escape"
        case .why: return "Control " + (KeyboardLayout.character(for: keyCode) == "/" ? "slash" : (KeyboardLayout.character(for: keyCode) ?? "slash"))
        case .speak: return "Control T"
        }
    }

    /// What the mic chip on the pill shows: the talk key that works everywhere, or ⌃T if that is off.
    static var talkLabel: String { TalkKeyChoice.saved == .off ? PillKey.speak.label : TalkKeyChoice.saved.label }

    var meaning: String {
        switch self {
        case .yes: return "Say yes"
        case .waveOff: return "Send Eti away"
        case .why: return "Ask why"
        case .speak: return "Hold to talk"
        }
    }
}

/// Looks keys up in the current keyboard layout, so the hint shows a key that exists on it.
enum KeyboardLayout {
    /// The character a key position types without modifiers, upper-cased. nil if it types nothing visible.
    static func character(for keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: chars, count: length).uppercased()
        return text.unicodeScalars.allSatisfy({ $0.properties.isWhitespace || $0.value < 0x20 }) ? nil : text
    }

    /// The key position that types this character without Shift on the current layout, if there is one.
    static func keyCode(producing character: String) -> UInt32? {
        (0..<UInt32(127)).first { self.character(for: $0) == character.uppercased() }
    }
}
