import Foundation

// The watcher's offer feed (backend/watch/README.md, "Offer feed protocol").
// Field names are the ones OfferBoard._snapshot writes in backend/watch/offers.py.

/// A calendar day without a time or a time zone (the follow-up date is date-only).
public struct DayDate: Equatable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init?(year: Int, month: Int, day: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let parts = DateComponents(calendar: cal, year: year, month: month, day: day)
        guard year >= 2000, year <= 2200, parts.isValidDate(in: cal) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// Strict "YYYY-MM-DD". Anything else is nil: Pip never guesses a date.
    public init?(iso: String) {
        let parts = iso.split(separator: "-", omittingEmptySubsequences: false)
        guard iso.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              iso.allSatisfy({ $0 == "-" || ("0"..."9").contains($0) }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        self.init(year: y, month: m, day: d)
    }

    public init(date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.year = c.year ?? 2000
        self.month = c.month ?? 1
        self.day = c.day ?? 1
    }

    public var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }
    public var description: String { iso }

    /// Due components for an all-day reminder: year, month and day only, no time.
    public var components: DateComponents { DateComponents(year: year, month: month, day: day) }

    private var utcDate: Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? Date(timeIntervalSince1970: 0)
    }

    /// "Mon 14 Dec"
    public var label: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE d MMM"
        return f.string(from: utcDate)
    }

    /// "Mon 14 Dec 2026"
    public var longLabel: String { "\(label) \(year)" }

    /// The next Monday to Friday strictly after this day (used by the demo offer only).
    public var nextWorkday: DayDate {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        var d = utcDate
        repeat {
            d = cal.date(byAdding: .day, value: 1, to: d) ?? d
        } while [1, 7].contains(cal.component(.weekday, from: d))
        return DayDate(date: d, calendar: cal)
    }
}

public struct GhostField: Decodable, Equatable, Sendable {
    public var fieldID: String
    public var label: String
    public var value: String

    enum CodingKeys: String, CodingKey {
        case fieldID = "field_id", label, value
    }

    public init(fieldID: String, label: String, value: String) {
        self.fieldID = fieldID
        self.label = label
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fieldID = try c.decodeIfPresent(String.self, forKey: .fieldID) ?? ""
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
    }
}

public struct RepeatTarget: Decodable, Equatable, Sendable {
    public let caseID: String
    public let label: String
    enum CodingKeys: String, CodingKey { case caseID = "case_id", label }
}

public struct Proposal: Decodable, Equatable, Sendable {
    public private(set) var actionType = ""
    public private(set) var workflowID = ""
    public private(set) var learnedFrom: [String] = []
    public private(set) var verifiedRunCount: Int?
    /// A model understood wording the rules don't know, and code confirmed the day: "Maybe follow up Mon 28 Dec?"
    public internal(set) var modelRead = false
    public private(set) var repeatTargets: [RepeatTarget] = []
    public var remainingCount: Int { repeatTargets.count }
    public var proposalID: String
    public var caseID: String
    public var decision: String
    public var kind: String
    public var routineName: String
    public var pillText: String
    public var what: String
    public var why: String
    public var sourceSummary: String
    public var requiresSendConfirmation: Bool
    public var ghostFields: [GhostField]

    enum CodingKeys: String, CodingKey {
        case proposalID = "proposal_id", caseID = "case_id", decision, kind
        case routineName = "routine_name", pillText = "pill_text", what, why
        case sourceSummary = "source_summary", requiresSendConfirmation = "requires_send_confirmation"
        case ghostFields = "ghost_fields"
        case workflowID = "workflow_id", actionType = "action_type", learnedFrom = "learned_from"
        case repeatTargets = "repeat_targets", remainingCount = "remaining_count", verifiedRunCount = "verified_run_count"
        case modelRead = "model_read"
    }

    public init(proposalID: String, caseID: String, decision: String = "offer", kind: String = "offer",
                routineName: String = "", pillText: String, what: String = "", why: String = "",
                sourceSummary: String = "", requiresSendConfirmation: Bool = false, ghostFields: [GhostField] = []) {
        self.proposalID = proposalID
        self.caseID = caseID
        self.decision = decision
        self.kind = kind
        self.routineName = routineName
        self.pillText = pillText
        self.what = what
        self.why = why
        self.sourceSummary = sourceSummary
        self.requiresSendConfirmation = requiresSendConfirmation
        self.ghostFields = ghostFields
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) throws -> String { try c.decodeIfPresent(String.self, forKey: key) ?? "" }
        proposalID = try text(.proposalID)
        caseID = try text(.caseID)
        decision = try text(.decision)
        kind = try text(.kind)
        routineName = try text(.routineName)
        pillText = try text(.pillText)
        what = try text(.what)
        why = try text(.why)
        sourceSummary = try text(.sourceSummary)
        requiresSendConfirmation = try c.decodeIfPresent(Bool.self, forKey: .requiresSendConfirmation) ?? false
        ghostFields = try c.decodeIfPresent([GhostField].self, forKey: .ghostFields) ?? []
        workflowID = try text(.workflowID)
        actionType = try text(.actionType)
        learnedFrom = try c.decodeIfPresent([String].self, forKey: .learnedFrom) ?? []
        if let n = try c.decodeIfPresent(Int.self, forKey: .verifiedRunCount), n >= 0 { verifiedRunCount = n }
        modelRead = try c.decodeIfPresent(Bool.self, forKey: .modelRead) ?? false
        if kind == "repeat_offer" {
            let targets = try c.decode([RepeatTarget].self, forKey: .repeatTargets)
            guard decision == "offer", actionType == "none", ghostFields.isEmpty, !targets.isEmpty,
                  targets.count == (try c.decode(Int.self, forKey: .remainingCount)),
                  Set(targets.map(\.caseID)).count == targets.count,
                  targets.allSatisfy({ !$0.caseID.isEmpty && $0.caseID != caseID }) else {
                throw DecodingError.dataCorruptedError(forKey: .repeatTargets, in: c,
                                                        debugDescription: "Invalid repeat suggestion")
            }
            repeatTargets = targets
        }
    }

    /// The follow-up day the brain proposes: ghost field "followup-date" (backend/recall/engine.py).
    /// nil when the field is missing or is not a strict ISO day.
    public var followUpDate: DayDate? {
        ghostFields.first(where: { $0.fieldID == "followup-date" }).flatMap { DayDate(iso: $0.value) }
    }
}

public struct FeedOffer: Decodable, Equatable, Sendable {
    public var offerID: String
    public var revision: Int
    public var binding: String
    public var window: String
    public var ageS: Double
    public var expiresInS: Double
    public var proposal: Proposal

    enum CodingKeys: String, CodingKey {
        case offerID = "offer_id", revision, binding, window, ageS = "age_s", expiresInS = "expires_in_s", state
    }
    enum StateKeys: String, CodingKey { case proposal, mode }

    public init(offerID: String, revision: Int, binding: String = "", window: String = "",
                ageS: Double = 0, expiresInS: Double = 0, proposal: Proposal) {
        self.offerID = offerID
        self.revision = revision
        self.binding = binding
        self.window = window
        self.ageS = ageS
        self.expiresInS = expiresInS
        self.proposal = proposal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offerID = try c.decode(String.self, forKey: .offerID)      // an offer without its id or
        revision = try c.decode(Int.self, forKey: .revision)       // revision cannot be answered
        binding = try c.decodeIfPresent(String.self, forKey: .binding) ?? ""
        window = try c.decodeIfPresent(String.self, forKey: .window) ?? ""
        ageS = try c.decodeIfPresent(Double.self, forKey: .ageS) ?? 0
        expiresInS = try c.decodeIfPresent(Double.self, forKey: .expiresInS) ?? 0
        let state = try c.nestedContainer(keyedBy: StateKeys.self, forKey: .state)
        proposal = try state.decode(Proposal.self, forKey: .proposal)
    }
}

public struct ParkedOffer: Decodable, Equatable, Sendable, Identifiable {
    public var offerID: String
    public var revision: Int
    public var caseID: String
    public var routineName: String
    public var pillText: String
    public var ageS: Double
    public var id: String { offerID }

    enum CodingKeys: String, CodingKey {
        case offerID = "offer_id", revision, caseID = "case_id", routineName = "routine_name"
        case pillText = "pill_text", ageS = "age_s"
    }

    public init(offerID: String, revision: Int, caseID: String = "", routineName: String = "",
                pillText: String = "", ageS: Double = 0) {
        self.offerID = offerID
        self.revision = revision
        self.caseID = caseID
        self.routineName = routineName
        self.pillText = pillText
        self.ageS = ageS
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offerID = try c.decode(String.self, forKey: .offerID)
        revision = try c.decode(Int.self, forKey: .revision)
        caseID = try c.decodeIfPresent(String.self, forKey: .caseID) ?? ""
        routineName = try c.decodeIfPresent(String.self, forKey: .routineName) ?? ""
        pillText = try c.decodeIfPresent(String.self, forKey: .pillText) ?? ""
        ageS = try c.decodeIfPresent(Double.self, forKey: .ageS) ?? 0
    }
}

/// Corrections have no approvable proposal until the watcher publishes the next revision.
public struct PendingNote: Decodable, Equatable, Sendable {
    public let offerID: String
    public let revision: Int
    public let binding: String
    public let window: String
    enum CodingKeys: String, CodingKey { case offerID = "offer_id", revision, binding, window }
}

public struct FeedSnapshot: Decodable, Equatable, Sendable {
    public var session: String
    public var revision: Int
    public var closed: Bool
    public var current: FeedOffer?
    public private(set) var pending: PendingNote?
    public var parked: [ParkedOffer]

    public init(session: String, revision: Int, closed: Bool = false, current: FeedOffer? = nil, parked: [ParkedOffer] = []) {
        self.session = session
        self.revision = revision
        self.closed = closed
        self.current = current
        self.parked = parked
    }

    enum CodingKeys: String, CodingKey { case session, revision, closed, current, parked }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        session = try c.decode(String.self, forKey: .session)
        revision = try c.decode(Int.self, forKey: .revision)
        closed = try c.decodeIfPresent(Bool.self, forKey: .closed) ?? false
        if c.contains(.current), try !c.decodeNil(forKey: .current) {
            let item = try c.nestedContainer(keyedBy: FeedOffer.CodingKeys.self, forKey: .current)
            let state = try item.nestedContainer(keyedBy: FeedOffer.StateKeys.self, forKey: .state)
            if try state.decodeIfPresent(String.self, forKey: .mode) == "pending" {
                guard try state.decodeNil(forKey: .proposal) else {
                    throw DecodingError.dataCorruptedError(forKey: .proposal, in: state,
                                                           debugDescription: "Unexpected pending proposal")
                }
                pending = try c.decode(PendingNote.self, forKey: .current)
            } else {
                current = try c.decode(FeedOffer.self, forKey: .current)
            }
        }
        parked = try c.decodeIfPresent([ParkedOffer].self, forKey: .parked) ?? []
    }

    public static func decode(_ data: Data) throws -> FeedSnapshot {
        try JSONDecoder().decode(FeedSnapshot.self, from: data)
    }
}

/// What the feed said to `POST /v1/act`.
public enum FeedAnswer: Equatable, Sendable {
    /// The board revision in the response may have advanced. Use the displayed revision for receipts.
    case accepted(offerID: String, proposalID: String, caseID: String)
    case recorded   // local feedback or dismissal, never a live approval
    case stale
    case unknown(String)

    private struct Reply: Decodable {
        let ok, forwarded: Bool
        let feedback_only: Bool?
        let mode, offer_id, proposal_id, case_id: String
    }

    public static func from(status: Int, body: Data) -> FeedAnswer {
        if status == 409 { return .stale }
        guard status == 200 else { return .unknown("HTTP \(status)") }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: body), reply.ok,
              !reply.offer_id.isEmpty, !reply.proposal_id.isEmpty, !reply.case_id.isEmpty else {
            return .unknown("unexpected reply")
        }
        guard reply.forwarded, reply.mode == "accepted", reply.feedback_only != true else { return .recorded }
        return .accepted(offerID: reply.offer_id, proposalID: reply.proposal_id, caseID: reply.case_id)
    }

    func authorizes(_ offer: PillOffer) -> Bool {
        if offer.isDemo { return self == .recorded }
        return self == .accepted(offerID: offer.offerID, proposalID: offer.proposalID, caseID: offer.caseID)
    }
}

public enum PillText {
    // Same rule as strip_key_hint in backend/watch/offers.py: the brain's pill ends with a key
    // hint ("Follow up Mon 14 Dec? ⌥↑"); the native pill shows its own key chip instead.
    private static let keyHint = try? NSRegularExpression(
        pattern: #"\s*(?:[⌥⌘⇧⌃]+\s*\S{1,3}|\[[^\]\n]{1,12}\])\s*$"#)

    public static func stripKeyHint(_ pill: String) -> String {
        let range = NSRange(pill.startIndex..., in: pill)
        return (keyHint?.stringByReplacingMatches(in: pill, range: range, withTemplate: "") ?? pill)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One line, at most `limit` characters.
    public static func oneLine(_ text: String, limit: Int = 120) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return line.count <= limit ? line : String(line.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
