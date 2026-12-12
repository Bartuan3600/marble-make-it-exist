import Foundation

// What Eti keeps about table fills between starts: the person's one limit, and the list of past runs.
// Both are small private JSON files on this Mac, like the reminder receipts.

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
    var sentence: String { "Leave rows over \(label) to me" }
}

public extension TablePreview {
    /// "INV-206 left for you: over €1,000." nil: the limit kept nothing out.
    var leftOutLine: String? {
        guard let limit, !leftOut.isEmpty else { return nil }
        func names(_ items: [LeftOut]) -> String {
            items.count <= 3 ? items.map(\.caseID).joined(separator: ", ") : "\(items.count) rows"
        }
        let over = leftOut.filter { !$0.unclear }, unclear = leftOut.filter(\.unclear)
        var parts: [String] = []
        if !over.isEmpty { parts.append("\(names(over)) left for you: over \(limit.label).") }
        if !unclear.isEmpty { parts.append("\(names(unclear)) left for you: couldn’t compare the amount.") }
        return parts.joined(separator: " ")
    }
}

// MARK: Files

/// One private JSON file. An unreadable file is moved aside, never overwritten.
private struct PrivateFile<Value: Codable> {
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
