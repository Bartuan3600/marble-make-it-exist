import Foundation

/// The three macOS permissions "Record a routine" needs. The recorder runs as a child of Etc.,
/// so macOS checks them against Etc. itself: the app checks first, before starting the child.
public enum RecordAccess {
    public enum Need: String, CaseIterable, Sendable {
        case accessibility = "Accessibility"
        case screenRecording = "Screen Recording"
        case inputMonitoring = "Input Monitoring"

        /// System Settings › Privacy & Security pane for this permission.
        public var pane: String {
            switch self {
            case .accessibility: return "Privacy_Accessibility"
            case .screenRecording: return "Privacy_ScreenCapture"
            case .inputMonitoring: return "Privacy_ListenEvent"
            }
        }
    }

    /// The needs that are off, in a fixed order (so the first one decides which pane opens).
    public static func missing(accessibility: Bool, screenRecording: Bool, inputMonitoring: Bool) -> [Need] {
        let on: [Need: Bool] = [.accessibility: accessibility, .screenRecording: screenRecording,
                                .inputMonitoring: inputMonitoring]
        return Need.allCases.filter { on[$0] != true }
    }

    /// One line for the Teach Eti card. Same words as the engine's message (backend/watch/teach_mac.py).
    public static func message(_ missing: [Need]) -> String {
        guard !missing.isEmpty else { return "" }
        return "Turn on Etc. in Privacy & Security › " + missing.map(\.rawValue).joined(separator: ", ") +
            ", then quit and reopen Etc. and record again."
    }
}
