import AppKit
import PipCore

/// Opens a prepared mail in Apple Mail. It never sends: the person reads the draft and sends it.
/// Needs no permission. There is no Undo for an open draft; the person closes it.
@MainActor
enum MailDraft {
    /// For the receipt, only after `open` returned true.
    static let receipt = "Draft open in Mail. You send it."

    /// false: Mail is missing, the text does not fit, or macOS could not hand it over.
    static func open(_ summary: MailSummary, to: String? = nil, comesForward: Bool = true) async -> Bool {
        guard let mail = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail"),
              let draft = summary.mailto(to: to) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        // The person may have gone on working elsewhere: then the draft waits in Mail and does not jump in front.
        configuration.activates = comesForward
        do {
            _ = try await NSWorkspace.shared.open([draft], withApplicationAt: mail, configuration: configuration)
            return true
        } catch {
            return false
        }
    }
}
