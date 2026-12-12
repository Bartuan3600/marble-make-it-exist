import Foundation

// The mail the person sends after a fill. Words and sums come from the verified rows, never from a model.
// Eti only prepares it: nothing here or in MailDraft.swift can send. The person checks it and sends it.

public struct MailSummary: Equatable, Sendable {
    public let subject: String
    /// The whole text, with every row.
    public var body: String { text(showing: lines.count) }

    private let opening: String
    private let lines: [String]
    private let total: String?
    /// What is not in the log: rows left to the person, not reached, or not confirmed.
    private let open: [String]

    /// nil: no row was verified, so there is nothing to report.
    public init?(process: KnownProcess, run: TableRun) {
        let preview = run.preview
        let rows = preview.rows.filter { $0.state == .verified }
        guard !rows.isEmpty else { return nil }
        let columns = Columns(process: process, preview: preview)
        func value(_ row: TablePreview.Row, _ column: Int?) -> String? {
            guard let column, row.values.indices.contains(column) else { return nil }
            let text = Self.plain(row.values[column])
            return text.isEmpty ? nil : text
        }
        func count(_ n: Int) -> String { "\(n) \(n == 1 ? process.item : process.items)" }

        let periods = Set(rows.map { value($0, columns.period) })
        let period = periods.count == 1 ? periods.first ?? nil : nil
        let logged = count(rows.count)
        let span = period.map { " for \($0)" } ?? ""
        subject = "\(logged) logged\(span)"
        opening = "I logged \(logged)\(span)."
        lines = rows.map { row in
            [Self.plain(row.caseID), value(row, columns.name), period == nil ? value(row, columns.period) : nil,
             value(row, columns.amount)].compactMap { $0 }.joined(separator: " · ")
        }
        total = columns.sharesCurrency(rows)
            ? Self.total(rows.map { value($0, columns.amount) ?? "" }).map { "Total: \($0)" } : nil

        func names(_ ids: [String]) -> String {
            ids.count <= 3 ? ids.map(Self.plain).joined(separator: ", ") : count(ids.count)
        }
        var open: [String] = []
        var reasons: [(text: String, ids: [String])] = []
        for item in preview.leftOut {
            let why = item.name.map(Self.plain)
                ?? (item.unclear ? "amount unclear" : preview.limit.map { "over \($0.label)" } ?? "over my limit")
            if let i = reasons.firstIndex(where: { $0.text == why }) { reasons[i].ids.append(item.caseID) }
            else { reasons.append((why, [item.caseID])) }
        }
        if !reasons.isEmpty {
            open.append("Left for me to check: " + reasons.map { "\(names($0.ids)) (\($0.text))" }.joined(separator: "; ") + ".")
        }
        // Written without a matching read-back counts as not confirmed.
        let failed = preview.rows.filter { $0.state == .failed || $0.state == .written }.map(\.caseID)
        if !failed.isEmpty { open.append("Not confirmed in the log: \(names(failed)).") }
        let pending = preview.rows.filter { $0.state == .pending }.map(\.caseID)
        if !pending.isEmpty { open.append("Not logged yet: \(names(pending)).") }
        self.open = open
    }

    private func text(showing shown: Int) -> String {
        var list = lines.prefix(shown).joined(separator: "\n")
        if shown < lines.count { list += (shown == 0 ? "" : "\n") + "and \(lines.count - shown) more" }
        return (["Hello,", opening, list, total].compactMap { $0 } + (open.isEmpty ? [] : [open.joined(separator: "\n")]))
            .joined(separator: "\n\n")
    }

    /// One line of text: a cell can hold line breaks, a subject and a list line cannot.
    private static func plain(_ text: String) -> String {
        text.split { $0.isWhitespace || $0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }
            .joined(separator: " ")
    }

    /// The sum, counted in whole cents. nil: an amount is unreadable, or they differ in currency.
    static func total(_ amounts: [String]) -> String? {
        var sum = 0
        var units = Set<String?>()
        for text in amounts {
            // Below this a Double still holds every cent.
            guard let amount = CellAmount(text), amount.value < 1e12 else { return nil }
            units.insert(amount.unit)
            sum += Int((amount.value * 100).rounded())
        }
        guard units.count == 1, let unit = units.first else { return nil }
        var whole = String(sum / 100)
        var at = whole.count - 3
        while at > 0 {
            whole.insert(",", at: whole.index(whole.startIndex, offsetBy: at))
            at -= 3
        }
        let cents = sum % 100
        return "\(unit ?? "")\(whole).\(cents < 10 ? "0" : "")\(cents)"
    }
}

// MARK: The link that opens it

public extension MailSummary {
    /// Opens a new mail with this text. A long list is cut to "and 12 more"; the total still covers every row.
    /// nil: it does not fit even without the list.
    func mailto(to: String? = nil, limit: Int = 8000) -> URL? {
        func link(_ shown: Int) -> String {
            "mailto:\(Self.encoded(to ?? ""))?subject=\(Self.encoded(subject))&body=\(Self.encoded(text(showing: shown)))"
        }
        let all = link(lines.count)
        if all.utf8.count <= limit { return URL(string: all) }
        var length = link(0).utf8.count + 12   // 12: one more line break and a longer number
        var shown = 0
        for line in lines {
            length += Self.encoded(line + "\n").utf8.count
            guard length <= limit else { break }
            shown += 1
        }
        let short = link(shown)
        return short.utf8.count <= limit ? URL(string: short) : nil
    }

    /// Everything but plain letters and digits is escaped, so no value can add a recipient or a field.
    private static func encoded(_ text: String) -> String {
        var allowed = CharacterSet(charactersIn: "a"..."z")
        allowed.insert(charactersIn: "A"..."Z")
        allowed.insert(charactersIn: "0"..."9")
        allowed.insert(charactersIn: "-._~@")
        return text.replacingOccurrences(of: "\n", with: "\r\n").addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

// MARK: Which column is which

/// Read from the columns of the run, the fields of the process and the cells. Not from one fixed header.
private struct Columns {
    let amount: Int?
    let period: Int?
    /// The first other text, such as who the statement is from.
    let name: Int?
    private let currency: Int?

    init(process: KnownProcess, preview: TablePreview) {
        let headers = preview.headers
        let keyHeader = preview.columns.first { $0.source == preview.key }?.destination
        let key = headers.firstIndex { $0 == keyHeader } ?? headers.firstIndex { process.key?.means($0) == true }
        let others = headers.indices.filter { $0 != key }
        func cells(_ column: Int) -> [String] {
            preview.rows.compactMap { $0.values.indices.contains(column) ? $0.values[column] : nil }
        }
        func called(_ column: Int, _ words: Set<String>) -> Bool {
            let header = headers[column]
            let source = preview.columns.first { $0.destination == header }?.source
            let field = process.field(for: header) ?? source.flatMap { process.field(for: $0) }
            let labels = [header, source, field?.name].compactMap { $0 } + (field?.aliases ?? [])
            return labels.contains { !words.isDisjoint(with: KnownProcess.Field.plain($0).split(separator: " ").map(String.init)) }
        }

        let currency = others.first { called($0, ["currency", "wahrung"]) }
        let named = others.filter { $0 != currency && called($0, ["amount", "total", "sum", "price", "cost", "betrag", "summe"]) }
        let money = others.filter { cells($0).contains { CellAmount($0)?.unit != nil } }
        let decimal = others.filter { column in
            cells(column).allSatisfy { CellAmount($0) != nil && $0.contains { $0 == "." || $0 == "," } }
        }
        // Two columns of money and no way to tell them apart: no amount, so no total.
        func only(_ found: [Int]) -> Int? {
            if found.count == 1 { return found[0] }
            let both = found.filter(named.contains)
            return both.count == 1 ? both[0] : nil
        }
        let amount = !money.isEmpty ? only(money) : !named.isEmpty ? only(named) : only(decimal)

        let period = others.first { column in
            column != amount && (called(column, ["period", "month", "quarter", "zeitraum", "monat", "quartal"])
                || cells(column).allSatisfy(Self.isPeriod))
        }
        self.amount = amount
        self.period = period
        self.currency = currency
        name = others.first { column in
            column != amount && column != period && column != currency
                && cells(column).contains { $0.contains(where: \.isLetter) }
        }
    }

    /// A currency in a column of its own has to be the same in every row, too.
    func sharesCurrency(_ rows: [TablePreview.Row]) -> Bool {
        guard let currency else { return true }
        return Set(rows.map { $0.values.indices.contains(currency) ? $0.values[currency] : "" }).count == 1
    }

    /// "November 2026", "Nov 2026", "2026-11", "11/2026", "Q4 2026"
    private static func isPeriod(_ text: String) -> Bool {
        let month = "jan|feb|mar|mär|apr|may|mai|jun|jul|aug|sep|oct|okt|nov|dec|dez"
        return text.range(of: #"^(?:(?:\#(month))\p{L}*\.? \d{4}|\d{4}-\d{2}|\d{2}/\d{4}|q[1-4] \d{4})$"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }
}
