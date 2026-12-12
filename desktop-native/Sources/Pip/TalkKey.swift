import AppKit
import Carbon.HIToolbox

/// The one key to talk to Eti, from any app: hold it, speak, let go.
///
/// It is a modifier key held by itself, so no shortcut is taken from another app. Any other key pressed
/// meanwhile means the person is using a shortcut: Eti forgets it. Which key that was is never looked at.
enum TalkKeyChoice: String, CaseIterable, Identifiable {
    case fn, rightCommand, rightOption, off

    static let defaultsKey = "talkKey"
    var id: String { rawValue }

    /// What the pill and the window show.
    var label: String {
        switch self {
        case .fn: return "fn"
        case .rightCommand: return "right ⌘"
        case .rightOption: return "right ⌥"
        case .off: return "Off"
        }
    }

    fileprivate var keyCode: Int? {
        switch self {
        case .fn: return kVK_Function
        case .rightCommand: return kVK_RightCommand
        case .rightOption: return kVK_RightOption
        case .off: return nil
        }
    }

    fileprivate var flag: NSEvent.ModifierFlags {
        switch self {
        case .fn: return .function
        case .rightCommand: return .command
        case .rightOption: return .option
        case .off: return []
        }
    }

    /// fn, as people know it from dictation. With Wispr Flow on this Mac both would listen, so right ⌘ there.
    static var standard: TalkKeyChoice {
        let wispr = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.wispr-flow") != nil
        return wispr ? .rightCommand : .fn
    }

    static var saved: TalkKeyChoice {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(TalkKeyChoice.init) ?? standard
    }
}

/// Watches the talk key. macOS delivers these events only with Accessibility, which Eti needs anyway.
@MainActor
final class TalkKey {
    var onTalk: (TalkEvent) -> Void = { _ in }
    /// A shorter press is not talking.
    static let holdSeconds = 0.22

    private enum State { case up, waiting, talking }
    private var state = State.up
    private var choice = TalkKeyChoice.off
    private var monitors: [Any] = []
    private var press = 0

    /// Also called again when Accessibility was just allowed: older monitors stay deaf.
    func watch(_ choice: TalkKeyChoice) {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        cancel()
        self.choice = choice
        guard choice != .off else { return }
        let kinds: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]
        if let all = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.noticed(event) }
        }) { monitors.append(all) }
        if let own = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.noticed(event) }
            return event
        }) { monitors.append(own) }
    }

    private func noticed(_ event: NSEvent) {
        guard event.type == .flagsChanged else {
            // A shortcut or a ⌘-click, not talking. Once Eti listens, a click is just the person pointing.
            if event.type == .keyDown || state == .waiting { cancel() }
            return
        }
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        if Int(event.keyCode) == choice.keyCode, held == choice.flag, state == .up {
            state = .waiting
            press += 1
            let mine = press
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.holdSeconds))
                guard let self, self.press == mine, self.state == .waiting else { return }
                self.state = .talking
                self.onTalk(.press)
            }
        } else if Int(event.keyCode) == choice.keyCode, !held.contains(choice.flag) {
            let talked = state == .talking
            state = .up
            if talked { onTalk(.release) }
        } else if state != .up {
            cancel()
        }
    }

    private func cancel() {
        let talked = state == .talking
        state = .up
        press += 1
        if talked { onTalk(.cancel) }
    }
}
