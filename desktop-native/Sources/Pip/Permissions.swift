import AppKit
import ApplicationServices
import CoreGraphics
import AVFoundation
import PipCore
import ServiceManagement
import Speech

/// Reads the states, and asks only when the person pressed a button. macOS shows its own prompts;
/// the app never answers one and never switches a permission on by itself.
enum Permissions {
    /// macOS does not tell "not asked" from "off" here.
    static func accessibility() -> Grant {
        AXIsProcessTrusted() ? .allowed : .notAsked
    }

    static func screenRecording() -> Grant {
        CGPreflightScreenCaptureAccess() ? .allowed : .notAsked
    }

    static func inputMonitoring() -> Grant {
        CGPreflightListenEventAccess() ? .allowed : .notAsked
    }

    static func recordingAccess() -> Access {
        var result = Access()
        result.accessibility = accessibility()
        result.screenRecording = screenRecording()
        result.inputMonitoring = inputMonitoring()
        return result
    }

    /// Run in the app process so macOS registers the bundle the person actually opened.
    @MainActor static func requestRecordingAccess(_ kind: PermissionKind) {
        switch kind {
        case .accessibility:
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        case .screenRecording:
            if CGRequestScreenCaptureAccess() { return }
        case .inputMonitoring:
            if CGRequestListenEventAccess() { return }
        default: return
        }
        open(pane: kind.pane)
    }

    /// Automation of Numbers (the table routine reads and fills through Apple Events).
    /// macOS answers only while Numbers runs. `ask: true` shows macOS's own question and waits
    /// for the answer, so call it off the main thread.
    static func numbers(ask: Bool = false) -> Grant {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: NumbersSource.bundleID).isEmpty else {
            return .later
        }
        let target = NSAppleEventDescriptor(bundleIdentifier: NumbersSource.bundleID)
        switch AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, ask) {
        case noErr: return .allowed
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        case OSStatus(errAEEventNotPermitted): return .denied
        default: return .later
        }
    }

    static func reminders(_ access: ActionAccess) -> Grant {
        switch access {
        case .allowed: return .allowed
        case .notAsked: return .notAsked
        case .denied: return .denied
        }
    }

    /// Answering by voice needs the microphone and speech recognition, both.
    static func microphone() -> Grant {
        guard canAskForVoice else { return .later }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let speech = SFSpeechRecognizer.authorizationStatus()
        if mic == .authorized, speech == .authorized { return .allowed }
        if [.denied, .restricted].contains(mic) || [.denied, .restricted].contains(speech) { return .denied }
        return .notAsked
    }

    /// Without the two usage texts macOS ends the app when it asks, so a bare binary never asks.
    static var canAskForVoice: Bool {
        ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"].allSatisfy {
            (Bundle.main.object(forInfoDictionaryKey: $0) as? String)?.isEmpty == false
        }
    }

    /// The System Settings pane where the person can change the answer.
    static func microphonePane() -> String {
        [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio))
            ? "Privacy_Microphone" : "Privacy_SpeechRecognition"
    }

    /// Speech is turned into text on this Mac when the Mac can do that for the current language.
    /// false: macOS may send the sound to Apple, and the first-start screen says so.
    /// Asked once: the answer does not change while the app runs.
    static let speechStaysOnMac = SFSpeechRecognizer()?.supportsOnDeviceRecognition ?? false

    static func open(pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// "Open at login", through macOS's own list of login items (System Settings › General › Login Items).
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    /// nil: done. Otherwise one line that says why not.
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            return "macOS did not change it: \(error.localizedDescription)"
        }
        if on, SMAppService.mainApp.status == .requiresApproval {
            return "Allow Etc. in System Settings › General › Login Items."
        }
        return nil
    }
}

/// The routines that exist today. Each can be paused; a paused routine makes no offers.
enum RoutineKind: String, CaseIterable, Identifiable {
    case tableFill
    case reminders

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tableFill: return "Numbers table fill"
        case .reminders: return "Invoice follow-up reminders"
        }
    }

    /// The two words on the window's main page.
    var short: String {
        switch self {
        case .tableFill: return "Finish the rest"
        case .reminders: return "Follow up"
        }
    }

    /// When it speaks up, in a few words.
    var trigger: String {
        switch self {
        case .tableFill: return "When Eti knows the work"
        case .reminders: return "When a mail names a pay day"
        }
    }

    var example: String {
        switch self {
        case .tableFill: return "Open a document Eti knows and its table in Numbers, or do the first row yourself. Eti offers the rest, checks each row and can take them back."
        case .reminders: return "A mail promises something by a day, for example a payment. Eti offers a reminder for the next workday and can take it back."
        }
    }

    /// From where to where, and that it asks first. Nothing runs alone yet.
    var detail: String {
        switch self {
        case .tableFill: return "You fill one row, Eti offers the rest · asks first"
        case .reminders: return "A mail names a pay date, Eti offers a reminder · asks first"
        }
    }

    var pausedKey: String { "paused." + rawValue }
}
