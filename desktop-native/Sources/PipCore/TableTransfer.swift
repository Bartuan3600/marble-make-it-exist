// Shared table learning and execution. This file builds on its own with the Swift
// standard library. The host chooses the tables and provides a civil day for dismissal.

/// One saved, explicitly chosen document. Data rows exclude one header row.
public struct TableState: Codable, Hashable, Sendable {
    public let documentID: String
    public let sheet: String
    public let table: String
    public let headers: [String]
    public var rows: [[String]]
    // Display strings are what the person approves. Keep raw Numbers values too,
    // so an edit below the displayed precision still invalidates approval or Undo.
    var numbers: [Int: [Double?]]?

    public init(documentID: String, sheet: String, table: String, headers: [String], rows: [[String]]) {
        self.documentID = documentID
        self.sheet = sheet
        self.table = table
        self.headers = headers
        self.rows = rows
    }

    func sameTable(as other: Self) -> Bool {
        documentID == other.documentID && sheet == other.sheet && table == other.table
            && headers == other.headers && rows.count == other.rows.count
    }

    func sameRow(_ index: Int, as other: Self) -> Bool {
        rows[index] == other.rows[index] && numbers?[index] == other.numbers?[index]
    }

    func verifies(_ values: [String], at index: Int, replacing old: Self) -> Bool {
        guard sameTable(as: old), rows.indices.contains(index), rows[index].count == values.count,
              rows.indices.allSatisfy({ $0 == index || sameRow($0, as: old) }) else { return false }
        return values.indices.allSatisfy { c in
            CellAmount.matches(values[c], nil, rows[index][c], numbers?[index]?[c])
        }
    }
}

/// Compare a typed number with a written amount. Text-to-text comparisons and
/// identifiers stay exact. Never infer a currency or exchange one for another.
struct CellAmount: Equatable, Encodable {
    let unit: String?
    let value: Double

    init?(_ displayed: String, raw: Double? = nil) {
        var s = displayed[...]
        func currency(_ c: Character?) -> Bool {
            c?.unicodeScalars.first?.properties.generalCategory == .currencySymbol
        }
        if currency(s.first) { unit = String(s.removeFirst()) }
        else if currency(s.last) { unit = String(s.removeLast()) }
        else { unit = nil }
        func space(_ c: Character) -> Bool { c == " " || c == "\u{a0}" || c == "\u{202f}" }
        while let c = s.first, space(c) { s.removeFirst() }
        while let c = s.last, space(c) { s.removeLast() }

        // A single separator followed by three digits is ambiguous in text.
        // A Numbers cell supplies the stored value to disambiguate its display.
        var fraction = ""
        var decimal: Character?
        if let p = s.lastIndex(where: { $0 == "." || $0 == "," }) {
            let tail = s[s.index(after: p)...]
            if (1...2).contains(tail.count) {
                decimal = s[p]
                fraction = String(tail)
                s = s[..<p]
            } else if raw == nil { return nil }
        }
        func digit(_ c: Character) -> Bool { c.isASCII && c.isNumber }
        if let group = s.first(where: { !digit($0) }) {
            guard group != decimal, group == "," || group == "." || space(group) else { return nil }
            let parts = s.split(separator: group, omittingEmptySubsequences: false)
            guard (1...3).contains(parts[0].count), parts.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
            s = parts.joined()[...]
        }
        guard !s.isEmpty, s.count == 1 || s.first != "0", s.count + fraction.count <= 15,
              s.allSatisfy(digit), fraction.allSatisfy(digit),
              let amount = Double(String(s) + (fraction.isEmpty ? "" : "." + fraction)),
              raw == nil || raw == amount else { return nil }
        value = amount
    }

    static func matches(_ a: String, _ x: Double?, _ b: String, _ y: Double?) -> Bool {
        if x == nil && y == nil { return a == b }
        guard let lhs = CellAmount(a, raw: x), let rhs = CellAmount(b, raw: y) else { return false }
        return lhs == rhs
    }

    // A manually entered currency can stay text in a different locale. Only rows
    // that were there before may use this equivalence. Saved text must read back exactly.
    static func matchesExample(_ a: String, _ x: Double?, _ b: String, _ y: Double?) -> Bool {
        if x == nil, y == nil, a != b {
            guard let amount = CellAmount(a), amount.unit != nil else { return false }
            return amount == CellAmount(b)
        }
        return matches(a, x, b, y)
    }
}

/// "Leave rows over €1,000 to me": rows with a higher amount are never offered. A row whose amount
/// cannot be compared (no readable number, another currency) is left to the person too.
public struct AmountLimit: Codable, Hashable, Sendable {
    /// A currency symbol, or nil for a plain number.
    public let unit: String?
    public let value: Double

    public init(unit: String?, value: Double) {
        self.unit = unit
        self.value = value
    }

    enum Verdict { case allowed, over, unclear }

    private static let names = ["amount", "total", "price", "cost", "sum", "betrag"]

    func verdict(headers: [String], row: [String], numbers: [Double?]?) -> Verdict {
        var answer = Verdict.allowed
        for c in row.indices {
            let header = headers[c].lowercased()
            let named = Self.names.contains { name in header.split(whereSeparator: { !$0.isLetter }).contains { $0 == name } }
            guard let amount = CellAmount(row[c], raw: numbers?[c]) else {
                if named { answer = .unclear }
                continue
            }
            guard named || amount.unit != nil else { continue }   // an ID or a quantity is not money
            if let unit, let other = amount.unit, unit != other { answer = .unclear; continue }
            if amount.value > value { return .over }
        }
        return answer
    }
}

public protocol TableReader: Sendable {
    func read() throws -> TableState
}

public protocol TableWriter: TableReader {
    /// Opt in only for reversible row fills with checked read-back and Undo.
    var allowsVoiceApproval: Bool { get }
    /// A form: one record whose empty fields may be completed from the source row its ID names,
    /// matched by field name. Tables never opt in.
    var completesRows: Bool { get }
    /// Recheck the whole snapshot before replacing one physical row. Row 1 is the header.
    func replace(row: Int, expected: TableState, with values: [String]) throws
    /// Return a fresh snapshot after writing. A native adapter can do all three
    /// checks (source, destination, result) in the same trip to the app.
    func replaceAndRead(row: Int, expected: TableState, with values: [String],
                        checking source: (reader: any TableReader, state: TableState)?) throws -> TableState
}

public extension TableWriter {
    var allowsVoiceApproval: Bool { false }
    var completesRows: Bool { false }

    func replaceAndRead(row: Int, expected: TableState, with values: [String],
                        checking source: (reader: any TableReader, state: TableState)?) throws -> TableState {
        if let source {
            guard try source.reader.read() == source.state, try read() == expected else { throw TableError.changed }
            try Task.checkCancellation()
        }
        try replace(row: row, expected: expected, with: values)
        return try read()
    }
}

/// A choice names a field or a presentation, never a row to write.
public enum TableQuestion: Equatable, Sendable {
    public enum Choice: Sendable { case first, second }
    case source(destination: String, first: String, second: String)
    /// First uses the new format, second keeps the source text.
    case dateFormat(destination: String, format: TableDateFormat)
}

/// Only two unambiguous forms of the same calendar day. No locale or time zone inference.
public enum TableDateFormat: String, Sendable {
    case iso = "YYYY-MM-DD"
    case dotted = "DD.MM.YYYY"

    static func read(_ text: String) -> Self? {
        guard text.utf8.count == 10 else { return nil }
        let iso = text.contains("-")
        let parts = text.split(separator: iso ? "-" : ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              parts[1].count == 2, parts[iso ? 2 : 0].count == 2,
              let year = Int(parts[iso ? 0 : 2]), (2000...2200).contains(year),
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[iso ? 2 : 0]) else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...days[month - 1]).contains(day) ? (iso ? .iso : .dotted) : nil
    }

    func render(_ text: String) -> String? {
        guard let from = Self.read(text) else { return nil }
        if from == self { return text }
        return text.split(separator: from == .iso ? "-" : ".").reversed().joined(separator: self == .iso ? "-" : ".")
    }

    static func change(from original: String, to corrected: String) -> Self? {
        guard original != corrected, let format = read(corrected), format.render(original) == corrected else { return nil }
        return format
    }
}

/// Only a confirmed date style travels to a later batch on this pair. No cell values.
private struct DatePreference: Equatable, Sendable {
    let source, target: [String]
    let mapping: [Int]
    let column: Int
    let format: TableDateFormat

    static func layout(_ table: TableState) -> [String] {
        [table.documentID, table.sheet, table.table] + table.headers
    }
}

private struct Answer: Sendable {
    let question: TableQuestion
    let choice: TableQuestion.Choice
}

/// Match demonstrated copies. Equal values are evidence for all matching columns.
/// A single consequential ambiguity can be resolved by a person, never by column order.
private struct CopyPattern {
    let example: String
    let rows: [TablePreview.Row]
    let leftOut: [TablePreview.LeftOut]
    let columns: [TablePreview.Column]
    let first: Int
    var question: TableQuestion?
    var date: DatePreference?
    /// Completes the person's own row `first` instead of filling the empty rows after it.
    var completing = false

    fileprivate static func safe(_ value: String) -> Bool {
        guard let c = value.first, !"=+-@".contains(c), value.count <= 256,
              value.first?.isWhitespace == false, value.last?.isWhitespace == false else { return false }
        return value.unicodeScalars.allSatisfy {
            ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }
    }

    /// Where the key column is. nil: one of the two tables cannot be used.
    private static func keyColumn(_ source: TableState, _ target: TableState, _ key: String) -> Int? {
        for t in [source, target] {
            guard Self.safe(t.documentID), Self.safe(t.sheet), Self.safe(t.table),
                  (2...26).contains(t.headers.count), t.headers.allSatisfy(Self.safe),
                  Set(t.headers.map { $0.lowercased() }).count == t.headers.count,
                  t.rows.allSatisfy({ $0.count == t.headers.count }) else { return nil }
        }
        guard source.documentID != target.documentID || source.sheet != target.sheet || source.table != target.table
        else { return nil }
        return source.headers.firstIndex(of: key)
    }

    init?(source: TableState, target: TableState, key: String, selected: String? = nil, limit: AmountLimit? = nil,
          names: [String] = [], preference: DatePreference? = nil, answer: Answer? = nil) {
        let width = target.headers.count
        let empty = [String](repeating: "", count: width)
        guard let keyIndex = Self.keyColumn(source, target, key),
              let first = target.rows.firstIndex(of: empty), first > 0,
              target.rows[first...].allSatisfy({ $0 == empty }),
              target.rows[first - 1].allSatisfy(Self.safe) else { return nil }

        // Stable IDs are the one field the selected source must identify.
        let keys = source.rows.map { $0[keyIndex] }
        let folded = Set(keys.map { $0.lowercased() })
        guard keys.allSatisfy(Self.safe), folded.count == source.rows.count else { return nil }
        let byKey = Dictionary(uniqueKeysWithValues: zip(keys, source.rows.indices))
        let last = target.rows[first - 1]
        let anchors = last.indices.filter { byKey[last[$0]] != nil }
        guard anchors.count == 1, let anchor = anchors.first else { return nil }

        var used = Set<String>()
        var candidates = Array(repeating: Set(source.headers.indices), count: width)
        for (row, example) in target.rows.prefix(first).enumerated() {
            let id = example[anchor]
            guard let input = byKey[id] else {
                // Older unrelated history can stay. Never skip a source ID in a conflicting column.
                guard !example.contains(where: { folded.contains($0.lowercased()) }) else { return nil }
                continue
            }
            guard used.insert(id).inserted, example.allSatisfy(Self.safe) else { return nil }
            for column in example.indices {
                candidates[column] = candidates[column].filter { c in
                    let value = source.rows[input][c]
                    if c == keyIndex || column == anchor { return value == example[column] }
                    let x = source.numbers?[input]?[c], y = target.numbers?[row]?[column]
                    return CellAmount.matchesExample(value, x, example[column], y)
                        || (x == nil && y == nil && TableDateFormat.change(from: value, to: example[column]) != nil)
                }
            }
        }
        var remaining: [[String]] = []
        var left: [TablePreview.LeftOut] = []
        for (index, row) in source.rows.enumerated() {
            let id = row[keyIndex]
            guard !used.contains(id), selected == nil || selected == id else { continue }
            if let name = OwnRule.match(names, in: row) { left.append(.init(caseID: id, unclear: false, name: name)); continue }
            switch limit?.verdict(headers: source.headers, row: row, numbers: source.numbers?[index]) ?? .allowed {
            case .allowed: remaining.append(row)
            case .over: left.append(.init(caseID: id, unclear: false))
            case .unclear: left.append(.init(caseID: id, unclear: true))
            }
        }
        guard !remaining.isEmpty, remaining.count <= target.rows.count - first else { return nil }
        let unresolved = candidates.indices.filter { candidates[$0].count != 1 }
        let fields = candidates.flatMap { $0 }
        guard unresolved.count <= 1, candidates[anchor] == [keyIndex],
              Set(fields).count == fields.count, let exampleIndex = byKey[last[anchor]]
        else { return nil }
        for (i, label) in target.headers.enumerated() {
            if let named = source.headers.firstIndex(where: { $0.lowercased() == label.lowercased() }),
               candidates[i] != [named] { return nil }
        }
        self.first = first
        self.example = last[anchor]
        leftOut = left
        let demo = source.rows[exampleIndex]
        if let column = unresolved.first {
            let pair = candidates[column].sorted()
            // Ask only if both complete alternatives are safe, only the field is
            // in doubt, and the answer makes a difference to an eligible row.
            guard pair.count == 2, pair.allSatisfy({ demo[$0] == last[column] }),
                  remaining.allSatisfy({ row in fields.allSatisfy { Self.safe(row[$0]) } }),
                  candidates.indices.allSatisfy({ i in candidates[i].allSatisfy {
                      TableDateFormat.change(from: demo[$0], to: last[i]) == nil
                  } }) else { return nil }
            let ask = TableQuestion.source(destination: target.headers[column],
                                           first: source.headers[pair[0]], second: source.headers[pair[1]])
            if let answer, answer.question == ask {
                candidates[column] = [pair[answer.choice == .first ? 0 : 1]]
            } else {
                guard remaining.contains(where: { $0[pair[0]] != $0[pair[1]] }) else { return nil }
                question = ask
                columns = []
                rows = []
                return
            }
        }
        let mapping = candidates.compactMap(\.first)
        guard mapping.count == width else { return nil }
        let changes = mapping.indices.filter { TableDateFormat.change(from: demo[mapping[$0]], to: last[$0]) != nil }
        guard changes.count <= 1 else { return nil }
        if let c = changes.first, let format = TableDateFormat.read(last[c]) {
            let rule = DatePreference(source: DatePreference.layout(source), target: DatePreference.layout(target),
                                      mapping: mapping, column: c, format: format)
            let ask = TableQuestion.dateFormat(destination: target.headers[c], format: format)
            if answer?.question == ask {
                date = answer?.choice == .first ? rule : nil
            } else {
                date = rule
                if preference != rule, remaining.contains(where: { TableDateFormat.read($0[mapping[c]]) != format }) {
                    question = ask
                }
            }
        } else if let preference, preference.source == DatePreference.layout(source),
                  preference.target == DatePreference.layout(target), preference.mapping == mapping,
                  TableDateFormat.read(last[preference.column]) != nil {
            date = preference
        }
        var rows: [TablePreview.Row] = []
        for (i, input) in remaining.enumerated() {
            var values = mapping.map { input[$0] }
            if let date {
                guard let text = date.format.render(values[date.column]) else { return nil }
                values[date.column] = text
            }
            guard values.allSatisfy(Self.safe) else { return nil }
            let id = input[keyIndex]
            rows.append(.init(caseID: id, label: id, range: TablePreview.range(first + i, width: mapping.count), values: values))
        }
        columns = mapping.indices.map { .init(source: source.headers[mapping[$0]], destination: target.headers[$0]) }
        self.rows = question == nil ? rows : []
    }

    /// A known process: the columns are given, so no row has to show them. Every row already there
    /// is complete. A row that names a source ID with other values is the person's: it is never
    /// written, and it is named in `leftOut`.
    init?(known mapping: [TablePreview.Column], source: TableState, target: TableState, key: String,
          limit: AmountLimit?, names: [String]) {
        guard let keyIndex = Self.keyColumn(source, target, key), mapping.count == target.headers.count else { return nil }
        let ordered = target.headers.compactMap { header in mapping.first { $0.destination == header } }
        let from = ordered.compactMap { source.headers.firstIndex(of: $0.source) }
        guard from.count == target.headers.count, Set(from).count == from.count,
              let anchor = from.firstIndex(of: keyIndex) else { return nil }
        let keys = source.rows.map { $0[keyIndex] }
        let folded = Set(keys.map { $0.lowercased() })
        guard keys.allSatisfy(Self.safe), folded.count == keys.count else { return nil }

        let empty = [String](repeating: "", count: target.headers.count)
        var used = Set<String>()
        var conflicts: [TablePreview.LeftOut] = []
        for (r, row) in target.rows.enumerated() where row != empty {
            guard !row.contains(where: Self.blank) else { return nil }   // the person is still typing
            func agrees(_ input: Int, _ c: Int) -> Bool {
                let value = source.rows[input][from[c]], x = source.numbers?[input]?[from[c]], y = target.numbers?[r]?[c]
                return c == anchor ? CellAmount.matches(value, x, row[c], y) : CellAmount.matchesExample(value, x, row[c], y)
            }
            guard let input = keys.indices.first(where: { agrees($0, anchor) }) else {
                // Never add a source ID again that is there in another column or another spelling.
                guard !row.contains(where: { folded.contains(Self.trimmed($0).lowercased()) }) else { return nil }
                continue
            }
            let id = keys[input]
            if !row.indices.allSatisfy({ agrees(input, $0) }), !conflicts.contains(where: { $0.caseID == id }) {
                conflicts.append(.init(caseID: id, unclear: false, differs: true))
            }
            used.insert(id)
        }
        guard let first = target.rows.firstIndex(of: empty),
              let fill = Self.fill(source, keyIndex, from, skipping: used, at: first,
                                   room: target.rows[first...].prefix { $0 == empty }.count, limit: limit, names: names)
        else { return nil }
        example = ""
        rows = fill.rows
        leftOut = conflicts + fill.leftOut
        columns = ordered
        self.first = first
    }

    /// The source rows to offer, placed from row `first` on. nil: none, too many or an unsafe value.
    private static func fill(_ source: TableState, _ keyIndex: Int, _ mapping: [Int], skipping used: Set<String>,
                             selected: String? = nil, at first: Int, room: Int, limit: AmountLimit?,
                             names: [String]) -> (rows: [TablePreview.Row], leftOut: [TablePreview.LeftOut])? {
        var remaining: [[String]] = []
        var left: [TablePreview.LeftOut] = []
        for (index, row) in source.rows.enumerated() {
            let id = row[keyIndex]
            guard !used.contains(id), selected == nil || selected == id else { continue }
            if let name = OwnRule.match(names, in: row) { left.append(.init(caseID: id, unclear: false, name: name)); continue }
            switch limit?.verdict(headers: source.headers, row: row, numbers: source.numbers?[index]) ?? .allowed {
            case .allowed: remaining.append(row)
            case .over: left.append(.init(caseID: id, unclear: false))
            case .unclear: left.append(.init(caseID: id, unclear: true))
            }
        }
        guard !remaining.isEmpty, remaining.count <= room else { return nil }
        var rows: [TablePreview.Row] = []
        for (i, input) in remaining.enumerated() {
            let values = mapping.map { input[$0] }
            guard values.allSatisfy(Self.safe) else { return nil }
            let id = input[keyIndex]
            rows.append(.init(caseID: id, label: id, range: TablePreview.range(first + i, width: mapping.count), values: values))
        }
        return (rows, left)
    }
}

/// Empty, or a blank to write on ("____"): a form field the engine may complete.
func blankField(_ value: String) -> Bool { value.allSatisfy { $0 == " " || $0 == "\t" || $0 == "_" } }

extension CopyPattern {
    static func blank(_ value: String) -> Bool { blankField(value) }

    static func trimmed(_ value: String) -> String {
        var s = Substring(value)
        while let c = s.first, c == " " || c == "\t" { s.removeFirst() }
        while let c = s.last, c == " " || c == "\t" { s.removeLast() }
        return String(s)
    }

    /// A form: the person typed one source ID into the last record; its empty fields take the source
    /// row's values for fields of the same name. A filled field that disagrees with that row stops it.
    init?(completing source: TableState, target: TableState, key: String, limit: AmountLimit? = nil, names: [String] = []) {
        guard let keyIndex = Self.keyColumn(source, target, key),
              let r = target.rows.lastIndex(where: { $0.contains { !Self.blank($0) } }) else { return nil }
        let keys = source.rows.map { $0[keyIndex] }
        guard keys.allSatisfy(Self.safe), Set(keys.map { $0.lowercased() }).count == source.rows.count else { return nil }
        let byKey = Dictionary(uniqueKeysWithValues: zip(keys, source.rows.indices))
        let row = target.rows[r]
        let anchors = row.indices.filter { byKey[Self.trimmed(row[$0])] != nil }
        guard anchors.count == 1, let anchor = anchors.first, let input = byKey[Self.trimmed(row[anchor])] else { return nil }
        func named(_ c: Int) -> Int? { source.headers.firstIndex { $0.lowercased() == target.headers[c].lowercased() } }
        if let n = named(anchor), n != keyIndex { return nil }
        guard OwnRule.match(names, in: source.rows[input]) == nil else { return nil }
        if limit?.verdict(headers: source.headers, row: source.rows[input], numbers: source.numbers?[input]) ?? .allowed != .allowed {
            return nil
        }
        var values = row
        var columns: [TablePreview.Column] = []
        for c in row.indices where c != anchor {
            guard let h = named(c) else { continue }
            let value = source.rows[input][h]
            if Self.blank(row[c]) {
                guard !value.isEmpty, Self.safe(value) else { return nil }
                values[c] = value
                columns.append(.init(source: source.headers[h], destination: target.headers[c]))
            } else if Self.trimmed(row[c]) != value {
                return nil
            }
        }
        guard !columns.isEmpty else { return nil }
        let id = keys[input]
        example = id
        rows = [.init(caseID: id, label: id, range: TablePreview.range(r, width: target.headers.count), values: values)]
        leftOut = []
        self.columns = columns
        first = r
        completing = true
    }
}

/// Optional, read-only experiment. The host forwards selections only for a consented
/// pair of tables. It cannot retrieve the prediction, approve it or save through this API.
/// Only offsets and process-local hashes survive a call. Never use these hashes for writes.
public struct TableShadow: Sendable {
    public enum Outcome: Equatable, Sendable { case ignored, example, matched, different }
    private struct Selection: Sendable {
        let before, start, slot, sourceIndex, keyIndex: Int
        let prediction: Int?
    }
    private var pending: Selection?
    private var observed: (after: Int, start: Int)?

    public init() {}

    /// Cancel on unrelated activity. Discard the whole study when permission ends.
    public mutating func interrupt() { pending = nil }

    /// The watcher already has both snapshots. Predict the next eligible record
    /// without selecting anything in Numbers or starting a second read.
    fileprivate mutating func expect(_ row: TablePreview.Row, at slot: Int,
                                     data: TableState, target: TableState, key: String) {
        guard let k = data.headers.firstIndex(of: key),
              let i = data.rows.firstIndex(where: { $0[k] == row.caseID }) else { return }
        pending = Selection(before: stamp(data, target, k), start: slot, slot: slot, sourceIndex: i,
                            keyIndex: k, prediction: row.values.hashValue)
    }

    /// Allow a row to be typed one cell at a time. Any other change invalidates
    /// the comparison, including switching records before the row is complete.
    fileprivate mutating func compare(data: TableState, table: TableState, previous: TableState) -> (Int, Outcome)? {
        guard let p = pending else { return nil }
        guard previous.sameTable(as: table), table.rows.indices.contains(p.slot),
              table.rows.indices.allSatisfy({ $0 == p.slot || previous.sameRow($0, as: table) })
        else { interrupt(); return nil }
        let row = table.rows[p.slot]
        guard row.count == table.headers.count, !row.allSatisfy(\.isEmpty) else { interrupt(); return nil }
        if row.contains("") { return nil }
        pending = nil
        let result = score(p, data: data, table: table)
        guard result == .matched || result == .different else { return nil }
        let keys = Set(data.rows.map { $0[p.keyIndex] })
        guard let actual = row.first(where: keys.contains),
              !table.rows.prefix(p.slot).contains(where: { $0.contains(actual) }) else { return nil }
        return (actual.hashValue, result)
    }

    /// Physical row 2 is the first data row. A new selection replaces any older one.
    public mutating func select(row: Int, key: String, source: any TableReader, target: any TableReader) {
        pending = nil
        guard row >= 2, let data = try? source.read(), let table = try? target.read(),
              data.rows.indices.contains(row - 2), let k = data.headers.firstIndex(of: key),
              data.rows.allSatisfy({ $0.count == data.headers.count }),
              let slot = table.rows.firstIndex(of: Array(repeating: "", count: table.headers.count))
        else { return }
        let before = stamp(data, table, k)
        // Prior entries, even perfect examples, cannot teach us without an observed change.
        let start = observed.flatMap { $0.after == before ? $0.start : nil } ?? slot
        var lesson = table
        lesson.rows.removeFirst(start)
        if let numbers = table.numbers {
            lesson.numbers = Dictionary(uniqueKeysWithValues: numbers.filter { $0.key >= start }.map { ($0.key - start, $0.value) })
        }
        let id = data.rows[row - 2][k]
        let prediction = CopyPattern(source: data, target: lesson, key: key, selected: id)?
            .rows.first?.values.hashValue
        pending = Selection(before: before, start: start, slot: slot, sourceIndex: row - 2,
                            keyIndex: k, prediction: prediction)
    }

    /// Consume once. Reconstruct the prior empty slot to exclude any other change.
    public mutating func readBack(source: any TableReader, target: any TableReader) -> Outcome {
        guard let p = pending else { return .ignored }
        pending = nil
        guard let data = try? source.read(), let table = try? target.read() else { return .ignored }
        return score(p, data: data, table: table)
    }

    private mutating func score(_ p: Selection, data: TableState, table: TableState) -> Outcome {
        guard table.rows.indices.contains(p.slot) else { return .ignored }
        let row = table.rows[p.slot]
        var prior = table
        prior.rows[p.slot] = Array(repeating: "", count: table.headers.count)
        prior.numbers?[p.slot] = nil
        if prior.numbers?.isEmpty == true { prior.numbers = nil }
        guard row.count == table.headers.count, row.allSatisfy(CopyPattern.safe),
              stamp(data, prior, p.keyIndex) == p.before,
              data.rows.indices.contains(p.sourceIndex), data.rows.allSatisfy({ $0.indices.contains(p.keyIndex) })
        else { return .ignored }
        let ids = data.rows.map { $0[p.keyIndex] }
        let keys = Set(ids)
        let anchors = row.filter(keys.contains)
        guard keys.count == ids.count, anchors.count == 1 else { return .ignored }
        // A different record is a miss too. Excluding it would inflate the score.
        if anchors[0] != ids[p.sourceIndex] || p.prediction.map({ $0 != row.hashValue }) == true {
            observed = nil
            return p.prediction == nil ? .ignored : .different
        }
        observed = (stamp(data, table, p.keyIndex), p.start)
        return p.prediction == nil ? .example : .matched
    }

    private func stamp(_ data: TableState, _ target: TableState, _ key: Int) -> Int {
        var h = Hasher()
        h.combine(data)
        h.combine(target)
        h.combine(key)
        return h.finalize()
    }
}

/// A preview of the exact cells in a reviewed table batch. A preview grants no write permission.
/// Values are ordered by the columns in this table. Missing provenance stays absent.
public struct TablePreview: Equatable, Sendable {
    public struct Row: Equatable, Identifiable, Sendable {
        public enum State: Equatable, Sendable { case pending, written, verified, failed }
        public internal(set) var state: State = .pending
        public let caseID: String
        public let label: String
        public let range: String
        public internal(set) var values: [String]
        public var id: String { caseID + " " + range }

        public init(caseID: String, label: String, range: String, values: [String], state: State = .pending) {
            self.caseID = caseID
            self.label = label
            self.range = range
            self.values = values
            self.state = state
        }
    }

    /// Which source column fills which column of the destination, as the example row showed it.
    public struct Column: Codable, Equatable, Sendable {
        public let source: String
        public let destination: String

        public init(source: String, destination: String) {
            self.source = source
            self.destination = destination
        }
    }

    /// A row left to the person: by their own limit or rule, or because the table already has it with
    /// other values. `unclear`: its amount could not be compared.
    public struct LeftOut: Codable, Equatable, Sendable {
        public let caseID: String
        public let unclear: Bool
        /// The name in the person's own rule that kept this row out.
        public var name: String?
        /// The table already has this ID with other values. Eti never overwrites them.
        public var differs = false
    }

    static func range(_ index: Int, width: Int) -> String {
        let end = String("ABCDEFGHIJKLMNOPQRSTUVWXYZ".prefix(width).suffix(1))
        return "A\(index + 2):\(end)\(index + 2)"
    }

    public let destination: String
    public let headers: [String]
    public internal(set) var rows: [Row]
    public internal(set) var leftOut: [LeftOut] = []
    public internal(set) var columns: [Column] = []
    /// The table the rows come from, and its ID column.
    public internal(set) var sourceTable = ""
    public internal(set) var key = ""
    /// The limit this offer was made under.
    public internal(set) var limit: AmountLimit?
    public let learnedFrom: [String]
    public let verifiedRunCount: Int?
    public var verifiedCount: Int { rows.filter { $0.state == .verified }.count }
    public internal(set) var elapsedMS: Int?
    public var remainingCount: Int { rows.count - verifiedCount }

    public init(destination: String, headers: [String] = [], rows: [Row], learnedFrom: [String] = [],
                verifiedRunCount: Int? = nil, elapsedMS: Int? = nil) {
        self.destination = destination
        self.headers = headers
        self.rows = rows
        self.learnedFrom = learnedFrom
        self.verifiedRunCount = verifiedRunCount
        self.elapsedMS = elapsedMS
    }
}

public struct TableRun: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case review, working(Int), done, failed(Int), stopped, dismissed
    }

    /// Only the engine that issued this preview accepts its identifier.
    public struct ID: Equatable, Sendable {
        private let token = UInt64.random(in: UInt64.min...UInt64.max)
        fileprivate init() {}
    }

    public let id: ID
    public internal(set) var phase: Phase
    public internal(set) var preview: TablePreview
    /// The ID in the row the person typed. Empty for a known process.
    public let example: String
    /// The columns came from a known process, not from a row the person typed.
    public internal(set) var isKnown = false
    public internal(set) var needsClarification = false
    public internal(set) var question: TableQuestion?
}

private enum TableError: Error { case changed }
public enum TableUndo: Equatable, Sendable { case removed, refused, unverified }

/// A session is scoped to an explicitly chosen source, key column and destination.
/// The caller forwards changes to observe(). Merely opening the table produces no offer,
/// unless the caller gives the mapping of a known process.
public actor TableBatch {
    private let table: any TableWriter
    private let source: any TableReader
    private let key: String
    /// The columns of a known process. nil: learn them from a typed row.
    private let mapping: [TablePreview.Column]?
    /// The tables of a known offer the person stopped or undid. They are not offered again as they are.
    private var quiet: (table: TableState, source: TableState)?
    private var original: TableState?
    private var inputs: TableState?
    private var first = 0
    /// The rows as they were before the approved run, which Undo puts back.
    private var before: [[String]] = []
    private var current: TableRun?
    private var answerUsed: Answer?
    private var preference: DatePreference?
    private var shadow = TableShadow()
    private var scored = Set<Int>()
    private var waitingForMatch = false
    /// Counts belong to this set of inputs. Predictions never authorize a change.
    public private(set) var predictions = (matched: 0, different: 0)
    private var stopRequested = false
    /// The person is changing this review right now. A yes would still mean the rows they just left out.
    private var changing: TableRun.ID?
    private var dismissedOn: String?
    private let today: @Sendable () -> String
    /// The person's saved limit, asked for at every new offer.
    private let limit: @Sendable () -> AmountLimit?
    /// Names whose rows the person keeps ("Leave Fern Press to me"), asked for at every new offer.
    private let names: @Sendable () -> [String]

    public init(table: any TableWriter, source: any TableReader, key: String,
                mapping: [TablePreview.Column]? = nil,
                limit: @escaping @Sendable () -> AmountLimit? = { nil },
                names: @escaping @Sendable () -> [String] = { [] },
                today: @escaping @Sendable () -> String) {
        self.init(table: table, source: source, key: key, mapping: mapping, limit: limit, names: names,
                  today: today, preference: nil)
    }

    private init(table: any TableWriter, source: any TableReader, key: String,
                 mapping: [TablePreview.Column]?,
                 limit: @escaping @Sendable () -> AmountLimit?,
                 names: @escaping @Sendable () -> [String],
                 today: @escaping @Sendable () -> String,
                 preference: DatePreference?) {
        self.preference = preference
        self.today = today
        self.limit = limit
        self.names = names
        self.table = table
        self.source = source
        self.key = key
        self.mapping = mapping
    }

    /// Keep a confirmed style through watcher renewal, leaving the old run intact for Undo.
    public func nextBatch() -> TableBatch {
        TableBatch(table: table, source: source, key: key, mapping: mapping, limit: limit, names: names,
                   today: today, preference: preference)
    }

    public func interruptPrediction() { shadow.interrupt() }

    /// A question stays on screen but cannot trigger a reminder, approval or write.
    public var visibleReviewID: TableRun.ID? { current?.phase == .review ? current?.id : nil }

    /// A reminder can only refer to the current unapproved review.
    public var pendingReviewID: TableRun.ID? { current?.phase == .review && current?.needsClarification == false ? current?.id : nil }

    func canApproveByVoice(_ id: TableRun.ID) -> Bool {
        // Check before the host can bring a background app forward. approve() checks
        // again immediately before writing, including between rows.
        table.allowsVoiceApproval && pendingReviewID == id && matchesReview()
    }

    private func matchesReview() -> Bool {
        guard let original, let inputs else { return false }
        return (try? table.read()) == original && (try? source.read()) == inputs
    }

    public func observe() -> TableRun? { review(requireNewRow: true) }

    /// Manual review of the most recently filled row, when explicitly requested.
    public func prepare() -> TableRun? { review(requireNewRow: false) }

    private func review(requireNewRow: Bool) -> TableRun? {
        guard current == nil || current?.phase == .review else { return nil }
        guard let base = try? table.read(), let data = try? source.read() else {
            shadow.interrupt()
            original = nil
            inputs = nil
            current = nil
            return nil
        }
        let previous = original
        let sameInput = inputs == data
        if current != nil, previous == base, sameInput { return nil }
        if !sameInput || previous?.sameTable(as: base) != true {
            shadow.interrupt()
            scored.removeAll()
            predictions = (0, 0)
            waitingForMatch = false
        } else if requireNewRow, let previous, previous != base,
                  let (record, outcome) = shadow.compare(data: data, table: base, previous: previous),
                  scored.insert(record).inserted {
            // Score before learning. Even a full last row or a wrong guess counts.
            waitingForMatch = outcome == .different
            if waitingForMatch { predictions.different += 1 } else { predictions.matched += 1 }
        }
        current = nil
        answerUsed = nil
        original = base
        inputs = data
        let limit = limit()
        let names = names()
        guard dismissedOn != today(),
              var pattern = pattern(data, base, limit: limit, names: names, preference: preference)
        else { return nil }
        if mapping != nil {
            if requireNewRow, let quiet, quiet == (base, data) { return nil }
        } else if requireNewRow {
            if pattern.completing {
                let typed = pattern.first
                guard sameInput, let previous, previous.sameTable(as: base),
                      !previous.sameRow(typed, as: base),
                      base.rows.indices.allSatisfy({ $0 == typed || previous.sameRow($0, as: base) })
                else { return nil }
            } else {
                let r = pattern.first - 1
                guard sameInput, let previous, previous.sameTable(as: base),
                      previous.rows[r].count == base.headers.count,
                      base.rows.indices.allSatisfy({ $0 == r || previous.sameRow($0, as: base) })
                else { return nil }
                if !previous.rows[r].contains("") {
                    let changed = base.headers.indices.filter { previous.rows[r][$0] != base.rows[r][$0] }
                    guard changed.count == 1, let c = changed.first,
                          previous.numbers?[r] == base.numbers?[r],
                          let format = TableDateFormat.change(from: previous.rows[r][c], to: base.rows[r][c]),
                          pattern.date?.column == c else { return nil }
                    // Changing the same cell back to the source spelling overrides
                    // the remembered choice, even during a still-open review.
                    if pattern.date?.format != format {
                        guard let plain = CopyPattern(source: data, target: base, key: key, limit: limit, names: names),
                              plain.question == nil, plain.date == nil else { return nil }
                        preference = nil
                        pattern = plain
                    }
                }
                if let row = pattern.rows.first {
                    shadow.expect(row, at: pattern.first, data: data, target: base, key: key)
                    // A wrong prediction earns no immediate repeat offer. Wait for
                    // a correct prediction on another record or an explicit review.
                    if waitingForMatch { return nil }
                }
            }
        }
        return present(pattern, data: data, base: base, limit: limit)
    }

    /// Answers are scoped to this question and these exact cells. The returned
    /// review has a new identifier and needs a separate approval.
    public func answer(_ id: TableRun.ID, choice: TableQuestion.Choice) -> TableRun? {
        guard let run = current, run.id == id, run.phase == .review, let question = run.question,
              let data = inputs, let base = original else { return nil }
        let answer = Answer(question: question, choice: choice)
        guard matchesReview(), limit() == run.preview.limit,
              let pattern = CopyPattern(source: data, target: base, key: key, limit: run.preview.limit,
                                        names: names(), preference: preference, answer: answer),
              pattern.question == nil else { stop(); return nil }
        answerUsed = answer
        if case .dateFormat = question { preference = pattern.date }
        if let row = pattern.rows.first {
            shadow.expect(row, at: pattern.first, data: data, target: base, key: key)
        }
        return present(pattern, data: data, base: base, limit: run.preview.limit)
    }

    private func present(_ pattern: CopyPattern, data: TableState, base: TableState, limit: AmountLimit?) -> TableRun {
        first = pattern.first
        let destination = [base.documentID, base.sheet, base.table].joined(separator: " › ")
        var preview = TablePreview(destination: destination, headers: base.headers, rows: pattern.rows, learnedFrom: [], verifiedRunCount: nil)
        preview.leftOut = pattern.leftOut
        preview.columns = pattern.columns
        preview.sourceTable = data.table
        preview.key = key
        preview.limit = limit
        let run = TableRun(id: TableRun.ID(), phase: .review, preview: preview, example: pattern.example,
                           isKnown: mapping != nil, needsClarification: pattern.question != nil, question: pattern.question)
        current = run
        return run
    }

    private func pattern(_ data: TableState, _ base: TableState, limit: AmountLimit?, names: [String],
                         preference: DatePreference? = nil, answer: Answer? = nil) -> CopyPattern? {
        if let mapping {
            if table.completesRows { return nil }   // a form has no empty rows to fill
            return CopyPattern(known: mapping, source: data, target: base, key: key, limit: limit, names: names)
        }
        if table.completesRows { return CopyPattern(completing: data, target: base, key: key, limit: limit, names: names) }
        return CopyPattern(source: data, target: base, key: key, limit: limit, names: names,
                           preference: preference, answer: answer)
    }

    func reviewForInput(_ id: TableRun.ID) -> TableRun? {
        guard let current, current.id == id else { return nil }
        switch current.phase {
        case .working, .review: return current
        default: return nil
        }
    }

    /// Asks for the change while this review cannot be approved. Stop and dismiss still work.
    func askForChange(_ id: TableRun.ID, _ ask: @Sendable () async -> TableChange?) async -> TableChange? {
        changing = id
        defer { if changing == id { changing = nil } }
        return await ask()
    }

    /// An edit consumes the old approval ID, including when the edit is unclear.
    /// The public steering path can only remove the last row or change a date.
    func revise(_ id: TableRun.ID, _ edit: @Sendable (TablePreview) -> TablePreview?) -> TableRun? {
        guard let run = current, run.id == id, run.phase == .review, run.question == nil else { return nil }
        shadow.interrupt()
        guard matchesReview() else {
            stop()
            return nil
        }
        let next = edit(run.preview)
        let updated = TableRun(id: .init(), phase: .review, preview: next ?? run.preview,
                               example: run.example, isKnown: run.isKnown, needsClarification: next == nil)
        current = updated
        return updated
    }

    /// Apply the saved limit (or its removal) to the offer on screen, and consume the old approval ID.
    /// Rows the person already took out by voice stay out. nil: no row is left to offer, and the
    /// review has ended. Nothing is read or written here: approve() checks both tables before every row.
    public func applyLimit(_ id: TableRun.ID) -> TableRun? {
        guard let run = current, run.id == id, run.phase == .review, let original, let inputs else { return nil }
        let limit = limit()
        shadow.interrupt()
        guard !run.needsClarification,
              let before = pattern(inputs, original, limit: nil, names: [], preference: preference, answer: answerUsed),
              let now = pattern(inputs, original, limit: limit, names: names(), preference: preference, answer: answerUsed),
              before.question == nil, now.question == nil else {
            stop()
            return nil
        }
        let shown = Dictionary(uniqueKeysWithValues: run.preview.rows.map { ($0.caseID, $0) })
        let known = Set(shown.keys).union(run.preview.leftOut.map(\.caseID))
        let dropped = Set(before.rows.map(\.caseID)).subtracting(known)
        var preview = run.preview
        preview.limit = limit
        preview.leftOut = now.leftOut.filter { !dropped.contains($0.caseID) }
        preview.rows = []
        for row in now.rows where !dropped.contains(row.caseID) {
            preview.rows.append(.init(caseID: row.caseID, label: row.label,
                                      range: TablePreview.range(first + preview.rows.count, width: preview.headers.count),
                                      values: shown[row.caseID]?.values ?? row.values))
        }
        guard !preview.rows.isEmpty else { stop(); return nil }
        let updated = TableRun(id: .init(), phase: .review, preview: preview, example: run.example, isKnown: run.isKnown)
        current = updated
        return updated
    }

    public func dismiss(_ id: TableRun.ID) -> TableRun? {
        guard var run = current, run.id == id, run.phase == .review else { return nil }
        dismissedOn = today()
        shadow.interrupt()
        current = nil
        original = nil
        run.phase = .dismissed
        return run
    }

    /// Keep a delayed key or button event attached to the run the person saw.
    public func stop(_ id: TableRun.ID) {
        guard current?.id == id else { return }
        stop()
    }

    /// Call on user intervention or a change of source while a run is pending.
    public func stop() {
        stopRequested = true
        shadow.interrupt()
        if current?.phase == .review {
            if let original, let inputs { quiet = (original, inputs) }
            current = nil
            original = nil
        }
    }

    @discardableResult
    public func approve(_ id: TableRun.ID, progress: @Sendable (TableRun) async -> Void = { _ in }) async -> TableRun? {
        guard var run = current, run.id == id, run.phase == .review, !run.needsClarification, changing != id,
              var expected = original, let inputs else { return nil }
        stopRequested = false
        shadow.interrupt()
        before = run.preview.rows.indices.map { expected.rows.indices.contains(first + $0) ? expected.rows[first + $0] : [] }
        let clock = ContinuousClock.now
        for index in run.preview.rows.indices {
            if index > 0 && (stopRequested || Task.isCancelled) {
                run.phase = .stopped
                break
            }
            run.phase = .working(index + 1)
            current = run
            await progress(run)
            if stopRequested || Task.isCancelled { run.phase = .stopped; break }
            let target = first + index
            let values = run.preview.rows[index].values
            do {
                let live = try table.replaceAndRead(row: target + 2, expected: expected, with: values,
                                                    checking: (source, inputs))
                run.preview.rows[index].state = .written
                await progress(run)
                guard live.verifies(values, at: target, replacing: expected) else { throw TableError.changed }
                expected = live
                original = live // Undo owns only the exact cells that passed readback.
                run.preview.rows[index].state = .verified
                await progress(run)
            } catch is CancellationError {
                run.phase = .stopped
                break
            } catch {
                run.preview.rows[index].state = .failed
                run.phase = .failed(index + 1)
                break
            }
        }
        if run.preview.remainingCount == 0 {
            let time = clock.duration(to: .now).components
            run.preview.elapsedMS = Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000)
            run.phase = .done
        }
        current = run
        return run
    }

    /// Compare all owned rows before removing any. Keep unrelated cells exactly as read.
    public func undo(_ id: TableRun.ID) -> TableUndo {
        guard let run = current, run.id == id, let base = original, run.preview.verifiedCount > 0 else { return .refused }
        if case .working = run.phase { return .refused }
        let empty = [String](repeating: "", count: base.headers.count)
        let owned = run.preview.rows.indices.filter { run.preview.rows[$0].state == .verified }
        do {
            var live = try table.read()
            guard base.sameTable(as: live),
                  owned.allSatisfy({ live.sameRow(first + $0, as: base) }) else { return .refused }
            for index in owned.reversed() {
                let target = first + index
                let restore = before.indices.contains(index) && before[index].count == empty.count ? before[index] : empty
                let after = try table.replaceAndRead(row: target + 2, expected: live, with: restore, checking: nil)
                live.rows[target] = restore
                live.numbers?[target] = nil
                if live.numbers?.isEmpty == true { live.numbers = nil }
                guard after == live else { throw TableError.changed }
            }
            if let inputs { quiet = (live, inputs) }
            current = nil
            original = nil
            return .removed
        } catch { return .unverified }
    }
}
