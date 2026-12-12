import Foundation
#if os(macOS) && canImport(FoundationModels)
import FoundationModels
#endif

/// Capture when editing begins. A note may only address that exact review.
public enum ReviewTarget: Equatable, Sendable {
    case table(TableRun.ID)
    case mail(session: String, offer: String, revision: Int, proposal: String, binding: String, window: String)
    /// Nothing is offered: the person held the talk key to say what to do. Each press is its own target.
    case open(UUID)

    public init?(snapshot: FeedSnapshot) {
        guard !snapshot.closed, let item = snapshot.current, !snapshot.session.isEmpty,
              !item.offerID.isEmpty, item.revision > 0, !item.proposal.proposalID.isEmpty,
              !item.window.isEmpty, item.binding == snapshot.session + "/" + item.proposal.caseID,
              PillOffer(feed: item) != nil || item.proposal.kind == "question" else { return nil }
        self = .mail(session: snapshot.session, offer: item.offerID, revision: item.revision,
                     proposal: item.proposal.proposalID, binding: item.binding, window: item.window)
    }
}

/// A plain yes approves the review it was said to, through the host's key path (the same call as
/// the yes key). A plain no declines it. Anything else is a question or a change.
public struct Instruction: Sendable, Equatable {
    public enum Intent: Equatable, Sendable {
        case why, stop, approve, edit(String)
        case rule(String, RuleScope), save, name(String)
    }
    public let target: ReviewTarget
    public let intent: Intent

    /// Whole answers only: "yes, but …" is a change, "yes?" is not a yes.
    static let handsFreeApprovals: Set<String> = [
        "yes", "yes please", "yes do it", "yes go ahead", "yes all", "yes all of them",
        "confirm", "approve", "save", "save it", "do it", "go ahead"
    ]
    // Only the visible Numbers flow opts into the additional exact spoken replies.
    static let tableApprovals = handsFreeApprovals.union(["yeah", "yep", "ja", "okay", "go"])
    static let approvals = handsFreeApprovals.union(["okay", "ok", "sure", "yep", "yeah"])
    static func canAnswerHandsFree(_ text: String, for target: ReviewTarget) -> Bool {
        if case .table = target { return tableApprovals.contains(answer(text)) }
        return handsFreeApprovals.contains(answer(text))
    }
    static func answer(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".! "))
            .split(whereSeparator: { $0 == " " || $0 == "," }).joined(separator: " ")
    }
    static let declines: Set<String> = ["no", "no thanks", "not now", "no not now", "nope", "stop", "cancel",
                                        "stop now", "cancel this", "skip it", "skip this"]

    private static let correctionPrefix = #"^(?:yes|ok|okay)[ ,.!—]+but[ ,.!—]+"#

    public static func requestsRunWithRule(_ words: String) -> Bool {
        let line = words.trimmingCharacters(in: .whitespaces)
        return line.lowercased().hasPrefix("yes") &&
            line.range(of: correctionPrefix, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public init?(_ text: String, for target: ReviewTarget) {
        guard text.unicodeScalars.count <= 280,
              !text.unicodeScalars.contains(where: {
                  [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
              }) else { return nil }
        self.target = target
        var line = text.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        let query = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
        if query == "why" || query.hasPrefix("why ") { intent = .why; return }
        let plain = Self.answer(line)
        if Self.declines.contains(plain) {
            intent = .stop
            return
        }
        // “Save” approves a reminder, but must never write a row in Numbers.
        if case .table = target, let routine = Self.routineIntent(line) {
            intent = routine
            return
        }
        if Self.approvals.contains(plain) || Self.canAnswerHandsFree(line, for: target) {
            intent = .approve
            return
        }
        if let prefix = line.range(of: Self.correctionPrefix, options: [.regularExpression, .caseInsensitive]) {
            line.removeSubrange(prefix)
            if case .table = target, let routine = Self.routineIntent(line) {
                intent = routine
                return
            }
        }
        guard !line.isEmpty else { return nil }
        intent = .edit(line)
    }

    /// Keep the person's spelling. Only an explicit “everywhere” broadens a rule.
    /// No intent here can approve rows. The host checks the current prompt before saving.
    static func routineIntent(_ text: String) -> Intent? {
        let line = text.trimmingCharacters(in: CharacterSet(charactersIn: " .!,"))
        guard !line.isEmpty, !line.contains("?") else { return nil }
        let plain = answer(line)
        if ["save", "save it", "save this", "save routine", "save as routine", "save as a routine",
            "save this routine", "save this as a routine", "save it as a routine"].contains(plain) {
            return .save
        }
        if let match = line.range(of: #"^(?:save(?: (?:this routine|it|this))? as|(?:name|call)(?: (?:this routine|it|this|the routine))?|(?:save )?(?:this )?routine (?:called|named)) +"#,
                                  options: [.regularExpression, .caseInsensitive]) {
            let name = line[match.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " .!,\"“”"))
            guard !name.isEmpty, name.count <= 80 else { return nil }
            return .name(name)
        }
        var rule = line
        var scope = RuleScope.routine
        if let global = rule.range(of: #"^everywhere[ ,]+|[ ,]+everywhere$"#,
                                   options: [.regularExpression, .caseInsensitive]) {
            rule.removeSubrange(global)
            scope = .everywhere
        }
        guard rule.range(of: #"^(?:always|never) +\S"#, options: [.regularExpression, .caseInsensitive]) != nil
        else { return nil }
        return .rule(rule, scope)
    }
}

/// On supported Macs, classify less direct requests after the deterministic grammar misses.
/// The model only sees the person's phrase, never the sheet. No generated text can approve,
/// save, select a wider scope or supply a value the person did not say.
public extension Instruction {
    static func mightDescribeRoutine(_ text: String, naming: Bool) -> Bool {
        guard !text.isEmpty, text.unicodeScalars.count <= 280,
              !text.unicodeScalars.contains(where: {
                  [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
              }), !text.contains("?"), routineIntent(text) == nil,
              !approvals.contains(answer(text)), !declines.contains(answer(text)) else { return false }
        let line = text.lowercased()
        if naming { return true }
        return line.range(of: #"\b(?:from now on|every time|each time|in future|in the future|remember to|as a rule|make a rule|going forward|always|never)\b"#,
                          options: .regularExpression) != nil
    }

    static func suggestRoutine(_ text: String, naming: Bool) async -> Intent? {
        guard mightDescribeRoutine(text, naming: naming), !Task.isCancelled else { return nil }
        #if os(macOS) && canImport(FoundationModels)
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability {
            let instruction = naming
                ? "Extract the exact routine name requested by the speaker. Return only that verbatim substring, or NONE if unclear."
                : "If the speaker asks to always exclude a named company or person, return only the exact company or person name copied verbatim. Otherwise return NONE."
            let session = LanguageModelSession(instructions: instruction)
            guard let reply = try? await session.respond(to: text), !Task.isCancelled else { return nil }
            return checkedSuggestion(reply.content, in: text, naming: naming)
        }
        #endif
        return nil
    }

    internal static func checkedSuggestion(_ result: String, in text: String, naming: Bool) -> Intent? {
        let value = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mightDescribeRoutine(text, naming: naming), !value.isEmpty, value.count <= 80,
              value.uppercased() != "NONE", !approvals.contains(answer(value)), !declines.contains(answer(value)),
              let match = text.range(of: value, options: .caseInsensitive),
              text[..<match.lowerBound].last?.isLetter != true,
              text[match.upperBound...].first?.isLetter != true else { return nil }
        let original = String(text[match])
        if naming { return .name(original) }
        let rule = "Always skip " + original
        guard text.range(of: #"(?i)\b(?:skip|omit|exclude|ignore|leave out|leave|avoid)\b"#,
                         options: .regularExpression) != nil,
              OwnRule.name(in: rule) == original else { return nil }
        return .rule(rule, .routine)
    }
}

/// `.approve`: the yes was for this exact review and it can be approved now. `TableBatch` leaves the
/// approval to the host (the yes key's path); `PillDriver` has already sent the yes key's event.
public enum SteeringReply: Equatable, Sendable {
    case explanation(String), approve, review(TableRun), pending, stopped, stale, unavailable
}

public extension TableBatch {
    /// `keep` saves a limit the person just said ("Leave rows over €1,000 to me"); the same limit then
    /// narrows this offer. false: it could not be saved, and the offer stays as it is.
    func respond(to instruction: Instruction, today: DayDate,
                 keep: @Sendable (AmountLimit) -> Bool = { _ in false },
                 interpret: (@Sendable (String, TablePreview) async -> TableChange?)? = nil) async -> SteeringReply {
        guard case .table(let id) = instruction.target, let run = reviewForInput(id) else { return .stale }
        if instruction.intent == .stop {
            stop()
            return .stopped
        }
        guard run.phase == .review else { return .stale }
        switch instruction.intent {
        case .why where run.isKnown: return .explanation("The open document and the table have the same fields.")
        case .why: return .explanation("The completed row for \(run.example) matched one source row and column order.")
        case .approve: return canApproveByVoice(id) ? .approve : .unavailable
        case .stop: return .stale
        case .rule, .save, .name: return .unavailable // Only the visible routine prompt can handle these.
        case .edit(let text):
            if let limit = AmountLimit(phrase: text) {
                guard keep(limit) else { return .unavailable }
                return applyLimit(id).map(SteeringReply.review) ?? .stopped
            }
            // The rules answer at once. Only words they don't know go to the model, and its answer is
            // checked against this very review: the rows may have changed, or been approved, meanwhile.
            if let interpret, run.preview.edit(text, today: today) == nil,
               let change = await askForChange(id, { await interpret(text, run.preview) }) {
                guard let review = revise(id, { $0.applying(change, today: today) }) else { return .stale }
                return .review(review)
            }
            guard let review = revise(id, { $0.edit(text, today: today) ?? $0.named(text) }) else { return .stale }
            return .review(review)
        }
    }
}

public extension TableBatch {
    /// The person takes one row out of the review on screen. The old approval ID is void, and the
    /// rows below move up. nil: nothing changed (the last row, another review, an unknown row), or the
    /// tables are no longer what was shown and the review has ended.
    func leaveOut(_ caseID: String, from id: TableRun.ID) -> TableRun? {
        guard pendingReviewID == id, let rows = reviewForInput(id)?.preview.rows, rows.count > 1,
              rows.contains(where: { $0.caseID == caseID }) else { return nil }
        let change = TableChange(understood: true, keep: rows.map(\.caseID).filter { $0 != caseID })
        // Only a date needs today, and this change has none.
        return revise(id) { $0.applying(change, today: DayDate(date: Date())) }
    }
}

private extension TablePreview {
    /// A model may only leave rows out and move the one date column to a later day. Anything else: nil, and
    /// Eti asks. The rows keep their own values; the free rows of the table are filled from the top again.
    func applying(_ change: TableChange, today: DayDate) -> TablePreview? {
        let ids = rows.map(\.caseID), wanted = Set(change.keep)
        guard change.understood, !wanted.isEmpty, wanted.isSubset(of: ids), Set(ids).count == ids.count else { return nil }
        var result = self
        result.rows = zip(rows.filter { wanted.contains($0.caseID) }, rows).map { row, place in
            Row(caseID: row.caseID, label: row.label, range: place.range, values: row.values)
        }
        if let text = change.date {
            guard let day = DayDate(iso: text), day.iso > today.iso, result.setDate(day) else { return nil }
        }
        return result == self ? nil : result
    }

    /// false: no single date column, or a cell in it is not a date.
    mutating func setDate(_ date: DayDate) -> Bool {
        let dates = headers.indices.filter { ["date", "due", "due date"].contains(headers[$0].lowercased()) }
        guard dates.count == 1, let column = dates.first,
              rows.allSatisfy({ $0.values[column] != $0.caseID && DayDate(iso: $0.values[column]) != nil })
        else { return false }
        for i in rows.indices { rows[i].values[column] = date.iso }
        return true
    }

    /// Apply the complete request or none of it. Never guess which date field to change.
    func edit(_ text: String, today: DayDate) -> TablePreview? {
        var result = self
        let line = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let parts = line.components(separatedBy: " and ")
        guard (1...2).contains(parts.count) else { return nil }
        var narrowed = false, changedDate = false
        for part in parts {
            if ["skip the last one", "skip the last row", "skip the last", "skip last"].contains(part) {
                guard !narrowed, result.rows.count > 1 else { return nil }
                result.rows.removeLast()
                narrowed = true
            } else if part.hasPrefix("only the first ") {
                let count = String(part.dropFirst("only the first ".count))
                let words = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
                guard !narrowed, let n = words.firstIndex(of: count).map({ $0 + 1 }) ?? Int(count),
                      n > 0, n < result.rows.count else { return nil }
                result.rows = Array(result.rows.prefix(n))
                narrowed = true
            } else {
                guard !changedDate, let prefix = ["use ", "make it ", "change the date to ", "set the date to "]
                    .first(where: { part.hasPrefix($0) }),
                      let date = today.resolve(String(part.dropFirst(prefix.count))), result.setDate(date)
                else { return nil }
                changedDate = true
            }
        }
        return result
    }
}

private extension DayDate {
    func resolve(_ phrase: String) -> DayDate? {
        if let exact = DayDate(iso: phrase), exact.iso > iso { return exact }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let start = calendar.date(from: components) else { return nil }
        let offset: Int
        if ["tomorrow", "tomorrow's date"].contains(phrase) {
            offset = 1
        } else {
            let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            guard let day = days.firstIndex(of: phrase) else { return nil }
            offset = (day + 8 - calendar.component(.weekday, from: start)) % 7
            guard offset > 0 else { return nil }
        }
        guard let next = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
        return DayDate(date: next, calendar: calendar)
    }
}

extension FeedSnapshot {
    func matches(_ target: ReviewTarget) -> Bool {
        guard !closed else { return false }
        if let pending, case .mail(let source, let id, let revision, _, let binding, let window) = target {
            return source == session && pending.offerID == id && pending.revision == revision
                && pending.binding == binding && pending.window == window
        }
        return target == ReviewTarget(snapshot: self)
    }
}
