/// What macOS lets Etc. do right now. Read fresh each time; reading never asks.
public enum Grant: Equatable, Sendable {
    case allowed
    /// macOS has not asked the person yet.
    case notAsked
    case denied
    /// macOS cannot tell right now (Numbers is not open, or this build has no usage text).
    case later
}

/// A fresh report from macOS. Attempting a request never counts as a grant.
public struct Access: Equatable, Sendable {
    public init() {}

    public var screenRecording = Grant.notAsked
    public var inputMonitoring = Grant.notAsked
    public var accessibility = Grant.notAsked
    public var numbers = Grant.later
    public var reminders = Grant.notAsked
    public var microphone = Grant.notAsked

    /// One click per request. A deferred prompt or denial must not trap the user on the same row.
    public func nextPermission(attempted: Set<PermissionKind>, numbersInstalled: Bool) -> PermissionKind? {
        PermissionKind.allCases.first { kind in
            guard !attempted.contains(kind) else { return false }
            switch kind.grant(self) {
            case .allowed: return false
            case .notAsked, .denied: return true
            case .later: return kind == .numbers && numbersInstalled
            }
        }
    }

    public var missingForRecording: [PermissionKind] {
        let required: [PermissionKind] = [.accessibility, .screenRecording, .inputMonitoring]
        return required.filter { $0.grant(self) != .allowed }
    }

    public var recordingReady: Bool { missingForRecording.isEmpty }
}

public enum PermissionKind: CaseIterable, Identifiable, Hashable, Sendable {
    case accessibility, screenRecording, inputMonitoring, numbers, reminders, microphone

    public var id: Self { self }

    public func grant(_ access: Access) -> Grant {
        switch self {
        case .accessibility: return access.accessibility
        case .screenRecording: return access.screenRecording
        case .inputMonitoring: return access.inputMonitoring
        case .numbers: return access.numbers
        case .reminders: return access.reminders
        case .microphone: return access.microphone
        }
    }
}
