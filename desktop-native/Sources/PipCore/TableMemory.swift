import Foundation

// What Eti keeps about table fills between starts: the person's one limit, the list of past runs,
// and the routines learned from them. All are small private JSON files on this Mac, like the reminder receipts.

// MARK: The limit, in words

public extension AmountLimit {
    /// Exactly one kind of sentence: "Leave invoices over €1,000 to me". nil for anything else;
    /// Eti never guesses what a rule could mean.
    init?(phrase: String) {
        var line = phrase.lowercased().replacingOccurrences(of: "\u{a0}", with: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".! "))
        let start = #"^(?:please )?(?:always )?(?:leave|skip)(?: all| any| the)?(?: invoices?| rows?| amounts?| anything| everything)?(?: that are)? (?:over|above|more than) "#
        guard let head = line.range(of: start, options: .regularExpression) else { return nil }
        line.removeSubrange(head)
        if let tail = line.range(of: #"(?: to me| for me| alone)$"#, options: .regularExpression) { line.removeSubrange(tail) }

        // Dictation may write "a thousand" where a person means 1,000.
        line = line.replacingOccurrences(of: #"\b(?:a|one) thousand\b"#, with: "1000", options: .regularExpression)

        let words = ["euros": "€", "euro": "€", "eur": "€", "dollars": "$", "usd": "$", "pounds": "£", "gbp": "£"]
        var unit: String?
        for symbol in ["€", "$", "£"] where line.contains(symbol) {
            guard unit == nil else { return nil }
            unit = symbol
            line = line.replacingOccurrences(of: symbol, with: "")
        }
        for (word, symbol) in words {
            guard let range = line.range(of: #"(?:^\#(word) | ?\#(word)$)"#, options: .regularExpression) else { continue }
            guard unit == nil else { return nil }
            unit = symbol
            line.removeSubrange(range)
        }
        line = line.trimmingCharacters(in: .whitespaces)
        // In a sentence "1,000" and "1.000" both mean one thousand; "1,50" and "1.50" are cents.
        guard line.range(of: #"^(?:\d{1,3}(?:([., ])\d{3})(?:\1\d{3})*|\d{1,9})(?:[.,]\d{1,2})?$"#, options: .regularExpression) != nil
        else { return nil }
        var cents = ""
        if let end = line.range(of: #"[.,]\d{1,2}$"#, options: .regularExpression) {
            cents = "." + line[end].dropFirst()
            line.removeSubrange(end)
        }
        guard let value = Double(line.filter(\.isNumber) + cents), value > 0 else { return nil }
        self.init(unit: unit, value: value)
    }

    /// "€1,000"
    var label: String {
        let format = NumberFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.numberStyle = .decimal
        format.usesGroupingSeparator = true
        format.minimumFractionDigits = value == value.rounded() ? 0 : 2
        format.maximumFractionDigits = 2
        return (unit ?? "") + (format.string(from: value as NSNumber) ?? "\(value)")
    }

    /// The rule as Eti says it back.
    var sentence: String { "Leave amounts over \(label) to me" }
}

public extension TablePreview {
    /// "INV-206 left for you: over €1,000." or "COM-1102 differs in the log, left for you."
    /// nil: nothing was kept out.
    var leftOutLine: String? {
        guard !leftOut.isEmpty else { return nil }
        func names(_ items: [LeftOut]) -> String {
            items.count <= 3 ? items.map(\.caseID).joined(separator: ", ") : "\(items.count) rows"
        }
        var parts: [String] = []
        let differing = leftOut.filter(\.differs)
        if !differing.isEmpty {
            parts.append("\(names(differing)) \(differing.count == 1 ? "differs" : "differ") in the log, left for you.")
        }
        for name in leftOut.compactMap(\.name).reduce(into: [String](), { if !$0.contains($1) { $0.append($1) } }) {
            parts.append("\(names(leftOut.filter { $0.name == name })) left for you: \(name).")
        }
        let over = leftOut.filter { $0.name == nil && !$0.unclear && !$0.differs }, unclear = leftOut.filter { $0.name == nil && $0.unclear }
        if !over.isEmpty, let limit { parts.append("\(names(over)) left for you: over \(limit.label).") }
        if !unclear.isEmpty { parts.append("\(names(unclear)) left for you: couldn’t compare the amount.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

// MARK: Files

/// One private JSON file. An unreadable file is moved aside, never overwritten.
struct PrivateFile<Value: Codable> {
    let url: URL?

    func load() -> Value? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let value = try? decoder.decode(Value.self, from: data) { return value }
        let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: aside)
        return nil
    }

    func save(_ value: Value) throws {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// The person's limit. One at a time: a new one replaces the old one.
public final class RuleBook: @unchecked Sendable {
    public struct Rule: Codable, Equatable, Sendable {
        public let limit: AmountLimit
        public let savedAt: Date
    }

    private let lock = NSLock()
    private let file: PrivateFile<Rule?>
    private var current: Rule?

    /// `url == nil` keeps the rule in memory only (tests, demos).
    public init(url: URL?) {
        file = PrivateFile(url: url)
        current = file.load() ?? nil
    }

    public var rule: Rule? { lock.withLock { current } }
    public var limit: AmountLimit? { rule?.limit }

    /// Returns false when the file could not be written; the old rule then stays.
    @discardableResult
    public func keep(_ limit: AmountLimit, at now: Date = Date()) -> Bool { set(Rule(limit: limit, savedAt: now)) }

    @discardableResult
    public func forget() -> Bool { set(nil) }

    private func set(_ rule: Rule?) -> Bool {
        lock.withLock {
            guard (try? file.save(rule)) != nil else { return false }
            current = rule
            return true
        }
    }
}

/// One approved table fill, as the window lists it. It records what happened; it grants no Undo:
/// only the engine's own run in memory can be undone.
public struct TableRecord: Codable, Equatable, Identifiable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        /// Still writing, or the app quit in the middle.
        case working
        case done, stopped, failed, undone
    }

    public struct Row: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case pending, verified, unverified }
        public let caseID: String
        public let values: [String]
        public let range: String
        public let state: State
    }

    public let id: String
    public let startedAt: Date
    public var outcome: Outcome
    public var rows: [Row]
    public let example: String
    /// The document's path, and the table's name in it.
    public let document: String
    public let table: String
    public let sourceTable: String
    public let key: String
    public let columns: [TablePreview.Column]
    public let leftOutLine: String?
    public let skippedSummary: String?

    public var verifiedCount: Int { rows.filter { $0.state == .verified }.count }

    public init(id: String = UUID().uuidString, startedAt: Date, run: TableRun, undone: Bool = false) {
        self.id = id
        self.startedAt = startedAt
        let preview = run.preview
        switch run.phase {
        case .done: outcome = .done
        case .failed: outcome = .failed
        case .stopped: outcome = .stopped
        case .working, .review, .dismissed: outcome = .working
        }
        if undone { outcome = .undone }
        let ended = outcome != .working
        rows = preview.rows.map { row in
            let state: Row.State
            switch row.state {
            case .verified: state = .verified
            case .failed: state = .unverified
            case .written: state = ended ? .unverified : .pending
            case .pending: state = .pending
            }
            return Row(caseID: row.caseID, values: row.values, range: row.range, state: state)
        }
        example = run.example
        let place = preview.destination.components(separatedBy: " › ")
        document = place.first ?? ""
        table = place.last ?? preview.destination
        sourceTable = preview.sourceTable
        key = preview.key
        columns = preview.columns
        leftOutLine = preview.leftOutLine
        skippedSummary = run.skippedSummary
    }
}

/// The last table fills, newest first, written at every step so a crash leaves a trace.
public final class TableRunBook: @unchecked Sendable {
    public static let keeps = 100
    private let lock = NSLock()
    private let file: PrivateFile<[TableRecord]>
    private var items: [TableRecord]

    public init(url: URL?) {
        file = PrivateFile(url: url)
        items = file.load() ?? []
    }

    public var all: [TableRecord] { lock.withLock { items } }

    public func put(_ record: TableRecord) throws {
        try lock.withLock {
            var next = items.filter { $0.id != record.id }
            next.append(record)
            next.sort { $0.startedAt > $1.startedAt }
            next = Array(next.prefix(Self.keeps))
            items = next          // the window shows it even if the disk is full
            try file.save(next)
        }
    }
}

// MARK: Routines the person taught

/// A pair of tables the person showed Eti with one row and then said yes to. It lists what was learned
/// and can be switched off. It never approves anything: every fill still starts with a typed row and a yes.
public struct LearnedRoutine: Codable, Equatable, Identifiable, Sendable {
    /// The document, sheet and table that is filled, and the table it is filled from.
    public let id: String
    public let document: String
    public let table: String
    public let sourceTable: String
    public let key: String
    public let columns: [TablePreview.Column]
    /// The row the person typed, newest approved fill.
    public let example: String
    public let learnedAt: Date
    public var isOn: Bool

    public static func id(of run: TableRun) -> String { run.preview.destination + " ‹ " + run.preview.sourceTable }

    init(run: TableRun, learnedAt: Date, isOn: Bool) {
        let record = TableRecord(startedAt: learnedAt, run: run)
        id = Self.id(of: run)
        document = record.document
        table = record.table
        sourceTable = record.sourceTable
        key = record.key
        columns = record.columns
        example = record.example
        self.learnedAt = learnedAt
        self.isOn = isOn
    }

    /// "Invoices → Invoice Log"
    public var title: String { "\(sourceTable) → \(table)" }
    /// "Payables"
    public var documentName: String { URL(fileURLWithPath: document).deletingPathExtension().lastPathComponent }
}

public final class RoutineBook: @unchecked Sendable {
    public static let keeps = 50
    private let lock = NSLock()
    private let file: PrivateFile<[LearnedRoutine]>
    private var items: [LearnedRoutine]

    /// `url == nil` keeps the routines in memory only (tests, demos).
    public init(url: URL?) {
        file = PrivateFile(url: url)
        items = file.load() ?? []
    }

    /// Newest first.
    public var all: [LearnedRoutine] { lock.withLock { items } }

    /// The person switched this pair of tables off. An unknown pair is never off.
    public func isOff(_ run: TableRun) -> Bool {
        let id = LearnedRoutine.id(of: run)
        return lock.withLock { items.contains { $0.id == id && !$0.isOn } }
    }

    /// Only a fill with a verified row teaches a routine. The same tables again update the one entry.
    @discardableResult
    public func learn(_ run: TableRun, at now: Date = Date()) -> Bool {
        guard run.preview.verifiedCount > 0, !run.preview.columns.isEmpty else { return false }
        let id = LearnedRoutine.id(of: run)
        return change { items in
            let old = items.first { $0.id == id }
            items.removeAll { $0.id == id }
            items.insert(LearnedRoutine(run: run, learnedAt: now, isOn: old?.isOn ?? true), at: 0)
            items = Array(items.prefix(Self.keeps))
        }
    }

    @discardableResult
    public func set(_ id: String, on: Bool) -> Bool {
        change { items in
            if let index = items.firstIndex(where: { $0.id == id }) { items[index].isOn = on }
        }
    }

    @discardableResult
    public func forget(_ id: String) -> Bool { change { $0.removeAll { $0.id == id } } }

    /// false: the file could not be written; the old list then stays.
    private func change(_ edit: (inout [LearnedRoutine]) -> Void) -> Bool {
        lock.withLock {
            var next = items
            edit(&next)
            guard (try? file.save(next)) != nil else { return false }
            items = next
            return true
        }
    }
}

// MARK: The person's own rules

/// A sentence the person wrote for Eti. Eti follows it when it names something to leave alone
/// ("Leave Fern Press to me"). Any other sentence is kept as a note and changes nothing.
public struct OwnRule: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let text: String
    public let savedAt: Date

    /// The name whose rows are left to the person. nil: a note. Worked out from the text each time.
    public var name: String? { Self.name(in: text) }

    /// Only "Leave X to me" and "Skip X", where X can be a name: not "the last one" or "big invoices".
    static func name(in text: String) -> String? {
        let line = text.trimmingCharacters(in: CharacterSet(charactersIn: ".! \u{a0}"))
        let form = #"^(?i:(?:please )?(?:always )?)(?:(?i:leave) (.+) (?i:to me|for me|alone)|(?i:skip) (.+))$"#
        guard let match = try? NSRegularExpression(pattern: form).firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) ?? Range(match.range(at: 2), in: line) else { return nil }
        var name = String(line[range])
        let lead = #"^(?i:everything|anything|all|any|the)?\s*(?i:invoices?|rows?|orders?|mails?)?\s*(?i:from|by) "#
        if let from = name.range(of: lead, options: .regularExpression) { name.removeSubrange(from) }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”' "))
        let lower = " " + name.lowercased() + " "
        let vague = [" over ", " under ", " above ", " below ", " than ", " if ", " when ", " until ", " and ", " or ", " except "]
        let general: Set = ["a", "an", "the", "this", "that", "these", "those", "it", "them", "my", "your", "everything", "anything",
                            "all", "any", "every", "each", "some", "row", "rows", "invoice", "invoices", "order", "orders", "mail",
                            "mails", "last", "first", "next", "big", "large", "small", "old", "new", "late", "open", "empty"]
        let start = name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init) ?? ""
        guard name.count >= 3, name.count <= 60, name.contains(where: \.isLetter), !general.contains(start), !vague.contains(where: lower.contains) else { return nil }
        return name
    }

    /// The first of the names that stands in one of the cells as whole words, in any case.
    static func match(_ names: [String], in row: [String]) -> String? {
        func edge(_ c: Character?) -> Bool { c.map { !$0.isLetter && !$0.isNumber } ?? true }
        return names.first { name in
            row.contains { cell in
                var from = cell.startIndex
                while let hit = cell.range(of: name, options: [.caseInsensitive, .diacriticInsensitive], range: from..<cell.endIndex) {
                    let before = hit.lowerBound == cell.startIndex ? nil : cell[cell.index(before: hit.lowerBound)]
                    if edge(before), edge(hit.upperBound == cell.endIndex ? nil : cell[hit.upperBound]) { return true }
                    from = hit.upperBound
                }
                return false
            }
        }
    }
}

public final class OwnRuleBook: @unchecked Sendable {
    public static let keeps = 50, longest = 200
    private let lock = NSLock()
    private let file: PrivateFile<[OwnRule]>
    private var items: [OwnRule]

    /// `url == nil` keeps the rules in memory only (tests, demos).
    public init(url: URL?) {
        file = PrivateFile(url: url)
        items = file.load() ?? []
    }

    /// Newest first.
    public var all: [OwnRule] { lock.withLock { items } }
    /// The names Eti leaves to the person.
    public var names: [String] { all.compactMap(\.name) }

    /// false: empty, too long, or the file could not be written. The same sentence is kept once.
    @discardableResult
    public func add(_ text: String, at now: Date = Date()) -> Bool {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, text.count <= Self.longest else { return false }
        return change { items in
            items.removeAll { $0.text.lowercased() == text.lowercased() }
            items.insert(OwnRule(id: UUID().uuidString, text: text, savedAt: now), at: 0)
            items = Array(items.prefix(Self.keeps))
        }
    }

    @discardableResult
    public func forget(_ id: String) -> Bool { change { $0.removeAll { $0.id == id } } }

    private func change(_ edit: (inout [OwnRule]) -> Void) -> Bool {
        lock.withLock {
            var next = items
            edit(&next)
            guard (try? file.save(next)) != nil else { return false }
            items = next
            return true
        }
    }
}

// MARK: Explicitly saved routines

public enum RuleScope: String, Codable, Sendable { case routine, everywhere }

/// Bound to the exact pair the person selected. No examples, cell values or row IDs.
struct RoutineTables: Codable, Equatable, Sendable {
    let sourceDocument, sourceSheet, sourceTable: String
    let document, sheet, table, key: String

    init(_ source: TableState, _ target: TableState, key: String) {
        sourceDocument = source.documentID
        sourceSheet = source.sheet
        sourceTable = source.table
        document = target.documentID
        sheet = target.sheet
        table = target.table
        self.key = key
    }
}

public struct RoutineCandidate: Equatable, Sendable {
    let tables: RoutineTables
    var sourceHeaders: [String]?
    public let columns: [TablePreview.Column]
    public var key: String { tables.key }
    public var sourceTable: String { tables.sourceTable }
    public var table: String { tables.table }
    /// Keep the spoken label short. The mapping and match key stay in the details.
    public var suggestedName: String {
        let destination = table.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let source = sourceTable.lowercased()
        if destination.lowercased() == "invoice log" ||
            (destination.lowercased() == "log" && ["invoice", "invoices"].contains(source)) {
            return "Log invoices"
        }
        return String(destination.prefix(80))
    }
}

public struct SavedRoutine: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    let tables: RoutineTables
    public fileprivate(set) var name: String
    public fileprivate(set) var columns: [TablePreview.Column]
    public fileprivate(set) var rules: [String]
    fileprivate var sourceHeaders: [String]?
    public var originalHeaders: [String]? { sourceHeaders }
    fileprivate var copiesEnabled: Bool?
    // Older files have no evidence. IDs are opaque run receipts, never sheet contents.
    fileprivate var automaticEnabled: Bool?
    fileprivate var verifiedIDs: Set<String>?
    fileprivate var retiredIDs: Set<String>?
    public var allowsAutomatic: Bool { automaticEnabled ?? true }
    public var verifiedRuns: Int { verifiedIDs?.count ?? 0 }
    public var automatic: Bool { allowsAutomatic && verifiedRuns >= 3 && !columns.isEmpty }

    fileprivate mutating func clearTrust() {
        guard let verifiedIDs, !verifiedIDs.isEmpty else { return }
        retiredIDs = (retiredIDs ?? []).union(verifiedIDs)
        self.verifiedIDs = nil
    }

    public var allowsCopies: Bool { copiesEnabled ?? true }
    public var sourceTable: String { tables.sourceTable }
    public var table: String { tables.table }
    public var key: String { tables.key }
    public var document: String { tables.document }
    public var sheet: String { tables.sheet }
    public var sourceDocument: String { tables.sourceDocument }
    public var sourceSheet: String { tables.sourceSheet }
    public var learnedID: String { [document, sheet, table].joined(separator: " › ") + " ‹ " + sourceTable }
}

extension TablePreview {
    /// Short enough for the pill. Counts and reasons come from the engine's exclusions.
    var skippedSummary: String? {
        let skipped = leftOut
        let total = skipped.count + manuallySkipped
        guard total > 0 else { return nil }
        var reasons: [String] = []
        for row in skipped {
            let reason: String
            if let name = row.name { reason = name }
            else if row.differs { reason = "already in the log with changes" }
            else if row.unclear { reason = "unclear amount" }
            else if let limit { reason = "over \(limit.label)" }
            else { reason = "left for you" }
            if !reasons.contains(reason) { reasons.append(reason) }
        }
        if manuallySkipped > 0 { reasons.append("your choice") }
        return "\(total) skipped · " + reasons.joined(separator: ", ")
    }

}

public extension TableRun {
    var skippedSummary: String? { preview.skippedSummary }

    /// Only a completed, fully read-back copy can teach Eti. A partial form is not a copy.
    var candidate: RoutineCandidate? {
        guard phase == .done, fromRoutine == nil, !preview.rows.isEmpty, preview.remainingCount == 0,
              let tables = preview.routineTables, !preview.columns.isEmpty,
              preview.columns.count == preview.headers.count,
              preview.columns.contains(where: { $0.source == tables.key }) else { return nil }
        return RoutineCandidate(tables: tables, sourceHeaders: preview.routineSourceHeaders, columns: preview.columns)
    }
}

/// A confirmed sentence can predate saving the routine. Keep it scoped to its tables, but
/// grant automatic offers only when the person explicitly saves the verified mapping.
public final class SavedRoutineBook: @unchecked Sendable {
    private struct Storage: Codable {
        var items: [SavedRoutine] = []
        var everywhere: [String] = []
    }
    private let lock = NSLock()
    private let file: PrivateFile<Storage>
    private var storage: Storage

    public init(url: URL?) {
        file = PrivateFile(url: url)
        storage = file.load() ?? Storage()
    }

    public var all: [SavedRoutine] { lock.withLock { storage.items.filter { !$0.columns.isEmpty } } }
    public func contains(_ candidate: RoutineCandidate) -> Bool {
        lock.withLock { storage.items.contains { !$0.columns.isEmpty && $0.tables == candidate.tables } }
    }

    public var unsaved: [SavedRoutine] { lock.withLock { storage.items.filter { $0.columns.isEmpty } } }
    public var everywhere: [String] { lock.withLock { storage.everywhere } }

    struct Match: Equatable, Sendable {
        let saved: SavedRoutine?
        let rules: [String]
        var isCopy = false
        var ambiguous = false
    }

    /// The watcher can discover a saved key. Other callers explicitly select a key.
    /// Full path precedence keeps a different routine or its exclusions from leaking
    /// into a workbook that already has a binding. Only an untouched copy may inherit.
    func match(source: TableState, target: TableState, key: String, discover: Bool) -> Match {
        lock.withLock {
            let exact = storage.items.filter { item in
                (discover || item.key == key) && item.tables == RoutineTables(source, target, key: item.key)
            }
            guard exact.count <= 1 else {
                return Match(saved: nil, rules: storage.everywhere, ambiguous: true)
            }
            if let local = exact.first {
                return Match(saved: local.columns.isEmpty ? nil : local, rules: storage.everywhere + local.rules)
            }
            let none = Match(saved: nil, rules: storage.everywhere)
            guard discover, source.documentID == target.documentID, source.sheet == target.sheet,
                  target.documentID.lowercased().hasSuffix(".numbers"),
                  !target.rows.isEmpty, target.rows.allSatisfy({ $0.allSatisfy(\.isEmpty) }) else { return none }
            let copies = storage.items.filter { item in
                item.allowsCopies && !item.columns.isEmpty && item.document != target.documentID &&
                item.sourceDocument == item.document && item.document.lowercased().hasSuffix(".numbers") &&
                item.sheet == target.sheet && item.sourceSheet == source.sheet &&
                item.table == target.table && item.sourceTable == source.table &&
                item.columns.map(\.destination) == target.headers &&
                (item.sourceHeaders ?? item.columns.map(\.source)) == source.headers &&
                source.headers.contains(item.key)
            }
            guard copies.count == 1, let copy = copies.first else {
                return Match(saved: nil, rules: storage.everywhere, ambiguous: copies.count > 1)
            }
            return Match(saved: copy, rules: storage.everywhere + copy.rules, isCopy: true)
        }
    }

    @discardableResult
    public func setCopies(_ id: String, allowed: Bool) -> Bool {
        change { state in
            guard let index = state.items.firstIndex(where: { $0.id == id && !$0.columns.isEmpty }) else { return false }
            if state.items[index].allowsCopies != allowed { state.items[index].clearTrust() }
            state.items[index].copiesEnabled = allowed
            return true
        }
    }

    /// Call only after every row of a saved routine has passed read-back. The initial
    /// teaching run and rules-only records do not count. Repeated notifications are idempotent.
    @discardableResult
    public func recordVerified(_ id: String, runID: String) -> Bool {
        let receipt = runID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !receipt.isEmpty else { return false }
        return change { state in
            guard let i = state.items.firstIndex(where: { $0.id == id && !$0.columns.isEmpty }) else { return false }
            guard state.items[i].retiredIDs?.contains(receipt) != true else { return true }
            if state.items[i].verifiedIDs == nil { state.items[i].verifiedIDs = [] }
            state.items[i].verifiedIDs?.insert(receipt)
            return true
        }
    }

    @discardableResult
    public func setAutomatic(_ id: String, allowed: Bool) -> Bool {
        change { state in
            guard let i = state.items.firstIndex(where: { $0.id == id && !$0.columns.isEmpty }) else { return false }
            if state.items[i].allowsAutomatic != allowed { state.items[i].clearTrust() }
            state.items[i].automaticEnabled = allowed
            return true
        }
    }

    @discardableResult
    public func resetTrust(_ id: String) -> Bool {
        resetEvidence(for: id)
    }

    @discardableResult
    public func resetAllTrust() -> Bool { resetEvidence(for: nil) }

    /// A failed disk write must not leave the current session authorized after Undo.
    private func resetEvidence(for id: String?) -> Bool {
        lock.withLock {
            let indices = storage.items.indices.filter { id == nil || storage.items[$0].id == id }
            guard id == nil || !indices.isEmpty else { return false }
            for i in indices { storage.items[i].clearTrust() }
            return (try? file.save(storage)) != nil
        }
    }

    private func change(_ edit: (inout Storage) -> Bool) -> Bool {
        lock.withLock {
            var next = storage
            guard edit(&next), (try? file.save(next)) != nil else { return false }
            storage = next
            return true
        }
    }

    private static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @discardableResult
    public func save(_ candidate: RoutineCandidate, name: String) -> Bool {
        let name = Self.clean(name)
        guard !name.isEmpty, name.count <= 80 else { return false }
        return change { state in
            guard !state.items.contains(where: { !$0.columns.isEmpty &&
                ($0.tables == candidate.tables || $0.name.caseInsensitiveCompare(name) == .orderedSame) }) else { return false }
            let old = state.items.first { $0.tables == candidate.tables }
            state.items.removeAll { $0.tables == candidate.tables }
            state.items.insert(SavedRoutine(id: old?.id ?? UUID().uuidString, tables: candidate.tables,
                                            name: name, columns: candidate.columns, rules: old?.rules ?? [],
                                            sourceHeaders: candidate.sourceHeaders), at: 0)
            return true
        }
    }

    @discardableResult
    public func remove(_ id: String) -> Bool {
        change { state in
            guard let index = state.items.firstIndex(where: { $0.id == id }) else { return false }
            state.items.remove(at: index)
            return true
        }
    }

    /// Reuse the two deterministic exclusions. Preserve the person's exact sentence in storage.
    /// In particular, "never skip ..." is not an exclusion and stays a note.
    static func exclusion(_ text: String) -> (limit: AmountLimit?, name: String?) {
        let phrase = clean(text).replacingOccurrences(
            of: #"^(?:never (?:include|copy|add|for)|always exclude) "#,
            with: "skip ", options: [.regularExpression, .caseInsensitive])
        if let amount = AmountLimit(phrase: phrase) { return (amount, nil) }
        return (nil, OwnRule.name(in: phrase))
    }

    public static func isActionable(_ text: String) -> Bool {
        let rule = exclusion(text)
        return rule.name != nil || rule.limit != nil
    }

    /// The caller invokes this only on a second Yes, never at transcription time.
    @discardableResult
    public func confirm(_ text: String, scope: RuleScope, for run: TableRun) -> Bool {
        let text = Self.clean(text)
        guard run.phase == .review, !text.isEmpty, text.count <= OwnRuleBook.longest,
              let tables = run.preview.routineTables else { return false }
        func add(_ list: inout [String]) {
            if !list.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) { list.append(text) }
        }
        return change { state in
            if scope == .everywhere {
                let count = state.everywhere.count
                add(&state.everywhere)
                if state.everywhere.count != count {
                    for i in state.items.indices { state.items[i].clearTrust() }
                }
            } else if let i = state.items.firstIndex(where: { $0.tables == tables }) {
                let count = state.items[i].rules.count
                add(&state.items[i].rules)
                if state.items[i].rules.count != count { state.items[i].clearTrust() }
            } else {
                let name = RoutineCandidate(tables: tables, columns: []).suggestedName
                state.items.insert(SavedRoutine(id: UUID().uuidString, tables: tables, name: name,
                                                columns: [], rules: [text]), at: 0)
            }
            return true
        }
    }

    @discardableResult
    public func removeRule(_ text: String, routineID: String?) -> Bool {
        change { state in
            if let routineID {
                guard let i = state.items.firstIndex(where: { $0.id == routineID }),
                      let r = state.items[i].rules.firstIndex(of: text) else { return false }
                state.items[i].rules.remove(at: r)
                state.items[i].clearTrust()
                if state.items[i].columns.isEmpty && state.items[i].rules.isEmpty { state.items.remove(at: i) }
            } else {
                guard let i = state.everywhere.firstIndex(of: text) else { return false }
                state.everywhere.remove(at: i)
                for index in state.items.indices { state.items[index].clearTrust() }
            }
            return true
        }
    }
}

/// Shared only across successive batches of the same watch. A later Undo in the history
/// window must silence the restored snapshot even if a fresh batch already took over.
final class TableQuietSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var pair: (TableState, TableState)?

    func remember(_ table: TableState, _ source: TableState) {
        lock.withLock { pair = (table, source) }
    }

    func matches(_ table: TableState, _ source: TableState) -> Bool {
        lock.withLock { pair.map { $0 == (table, source) } ?? false }
    }
}
