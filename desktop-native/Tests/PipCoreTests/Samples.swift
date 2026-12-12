import Foundation
@testable import PipCore

/// Real feed payloads. Made by running OfferBoard from backend/watch/offers.py with the OFFER
/// dict of backend/tests/test_watch.py (and a reminder-draft answer of the mock API) and
/// printing `board.snapshot()` / `outcome_verdict(...)` as JSON. Not hand-written.
enum Samples {
    static let empty = #"""
    {"session": "11111111-2222-3333-4444-555555555555", "revision": 0, "closed": false, "current": null, "parked": []}
    """#

    static let current = #"""
    {"session": "11111111-2222-3333-4444-555555555555", "revision": 1, "closed": false, "current": {"offer_id": "offer-999cfe87710f", "revision": 1, "binding": "11111111-2222-3333-4444-555555555555/INV-204", "window": "8d76a8e0b579", "age_s": 4.2, "expires_in_s": 1795.8, "state": {"mode": "offer", "watching": true, "executes": false, "proposal": {"proposal_id": "prop-1", "case_id": "INV-204", "decision": "offer", "kind": "offer", "routine_name": "Invoice follow-up", "pill_text": "Follow up Mon 14 Dec? ⌥↑", "what": "Schedule follow-up: Mon 14 Dec", "why": "Reply names a payment date (Fri 11 Dec) → follow up next workday. More detail here.", "source_summary": "From 2 past runs", "requires_send_confirmation": false, "ghost_fields": [{"field_id": "followup-date", "label": "Follow-up", "value": "2026-12-14"}]}}}, "parked": []}
    """#

    // The current watcher also names the workflow and action. Keep the older fixture
    // above to exercise compatibility with feeds that omit either identifier.
    static let scheduled = current.replacingOccurrences(of: #""proposal_id": "prop-1""#, with:
        #""workflow_id":"invoice-follow-up","action_type":"schedule_followup","proposal_id": "prop-1""#)

    /// Current: a reminder draft (no follow-up day). Parked: the INV-204 offer.
    static let draftCurrentAndParked = #"""
    {"session": "11111111-2222-3333-4444-555555555555", "revision": 2, "closed": false, "current": {"offer_id": "offer-7105ad83210a", "revision": 2, "binding": "11111111-2222-3333-4444-555555555555/INV-118", "window": "870822b40597", "age_s": 1.0, "expires_in_s": 1799.0, "state": {"mode": "offer", "watching": true, "executes": false, "proposal": {"proposal_id": "prop-c971", "case_id": "INV-118", "decision": "offer", "kind": "offer", "routine_name": "Invoice follow-up", "pill_text": "Draft reminder INV-118? ⌥↑", "what": "Reminder draft to INV-118", "why": "Reply gives no firm payment date → reminder draft", "source_summary": "From 2 past runs · Draft only, not sent", "requires_send_confirmation": true, "ghost_fields": [{"field_id": "reminder-draft", "label": "Reminder draft", "value": "Hi INV-118,\n\nThanks for your reply about INV-118."}]}}}, "parked": [{"offer_id": "offer-999cfe87710f", "revision": 1, "case_id": "INV-204", "routine_name": "Invoice follow-up", "pill_text": "Follow up Mon 14 Dec? ⌥↑", "age_s": 5.2}]}
    """#

    static let closed = #"""
    {"session": "11111111-2222-3333-4444-555555555555", "revision": 4, "closed": true, "current": null, "parked": []}
    """#

    static let accepted = FeedAnswer.accepted(offerID: "offer-999cfe87710f", proposalID: "prop-1", caseID: "INV-204")
    static let actForwarded = #"""
    {"ok": true, "revision": 3, "mode": "accepted", "offer_id": "offer-999cfe87710f", "case_id": "INV-204", "proposal_id": "prop-1", "forwarded": true, "api_status": 200}
    """#
    static let actLocalOnly = #"""
    {"ok": true, "revision": 3, "mode": "accepted", "offer_id": "offer-999cfe87710f", "case_id": "INV-204", "proposal_id": "prop-1", "forwarded": false, "api_status": null}
    """#
    static let actStale = #"{"error": "stale", "revision": 3}"#
    static let actRejected = #"{"error": "api_rejected", "revision": 3, "api_status": 500}"#

    /// `python3 -m backend.watch --check` (backend/watch/macos.py check_report), both ways.
    static let checkAllowed = """
    Responsible app (pid 39591): /Users/someone/Projects/repo/desktop-native/dist/Etc.app
    Accessibility:    usable
    Screen Recording: usable
    Note: macOS checks the app above, which may be a helper (e.g. an inner lowercase claude.app), not the outer app you clicked. Enable exactly this one.
    Restart that app after changing a permission.
    """
    static let checkDenied = """
    Responsible app (pid 412): /Users/someone/Projects/repo/desktop-native/dist/Etc.app
    Accessibility:    NOT usable
    Screen Recording: NOT usable
    -> Enable /Users/someone/Projects/repo/desktop-native/dist/Etc.app in System Settings > Privacy & Security > Accessibility
    Restart that app after changing a permission.
    """

    static func snapshot(_ json: String) -> FeedSnapshot {
        try! FeedSnapshot.decode(Data(json.utf8))
    }

    static var offer: PillOffer { PillOffer(feed: snapshot(current).current!)! }

    /// A second, different offer in the same session.
    static func snapshot(offerID: String, revision: Int, proposalID: String, caseID: String, due: String,
                         parked: [ParkedOffer] = []) -> FeedSnapshot {
        let proposal = Proposal(proposalID: proposalID, caseID: caseID, routineName: "Invoice follow-up",
                                pillText: "Follow up? ⌥↑", why: "Reply names a payment date",
                                sourceSummary: "From 2 past runs",
                                ghostFields: [GhostField(fieldID: "followup-date", label: "Follow-up date", value: due)])
        return FeedSnapshot(session: "11111111-2222-3333-4444-555555555555", revision: revision,
                            current: FeedOffer(offerID: offerID, revision: revision, proposal: proposal), parked: parked)
    }
}
