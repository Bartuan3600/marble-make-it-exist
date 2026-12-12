import AppKit
import Foundation

// Line-based tables: CSV/TSV files, tab-separated blocks in .txt and .rtf, pipe tables in Markdown.
// An edit touches one line (or inserts or removes one line) and leaves every other character as it was.

/// Line positions in UTF-16 units, so the same edit applies to a String and to an attributed string.
struct LineMap {
    let text: NSString
    private(set) var starts: [Int] = []
    private(set) var ends: [Int] = []
    private(set) var eol = "\n"

    init(_ s: String) {
        text = s as NSString
        let n = text.length
        var i = 0, start = 0
        var sawEnd = false
        while i < n {
            let u = text.character(at: i)
            if u == 10 || u == 13 {
                starts.append(start); ends.append(i)
                let crlf = u == 13 && i + 1 < n && text.character(at: i + 1) == 10
                if !sawEnd { eol = crlf ? "\r\n" : (u == 13 ? "\r" : "\n"); sawEnd = true }
                i += crlf ? 2 : 1
                start = i
            } else { i += 1 }
        }
        if start < n { starts.append(start); ends.append(n) }
    }

    var count: Int { starts.count }
    func line(_ k: Int) -> String { text.substring(with: NSRange(location: starts[k], length: ends[k] - starts[k])) }

    struct Edit { let range: NSRange; let text: String }

    func set(_ k: Int, _ s: String) -> Edit { Edit(range: NSRange(location: starts[k], length: ends[k] - starts[k]), text: s) }
    /// The new line goes right after line k's text, before line k's own line ending.
    func insert(after k: Int, _ s: String) -> Edit { Edit(range: NSRange(location: ends[k], length: 0), text: eol + s) }
    /// Exact inverse of `insert(after: k - 1, …)`.
    func remove(_ k: Int) -> Edit { Edit(range: NSRange(location: ends[k - 1], length: ends[k] - ends[k - 1]), text: "") }
}

struct LineTable {
    var grid: GridTable
    var header: Int
    /// Line of each row; for a form, of each field.
    var rows: [Int]
    /// A list or form (nil: a grid of this style).
    var block: FoundBlock.Kind? = nil
}

extension LineStyle {
    /// Grids first, then lists and forms on the lines no grid uses. CSV and TSV files hold one grid only.
    func all(_ map: LineMap, sheet: String) -> [LineTable] {
        let grids = tables(map, sheet: sheet)
        if case .delimited = self { return grids }
        var used = Set<Int>()
        for t in grids {
            used.insert(t.header)
            used.formUnion(t.rows)
            if isPipes { used.insert(t.header + 1) }
        }
        let lines = (0..<map.count).map { PlainLine(text: map.line($0)) }
        return grids + BlockFinder.blocks(lines, sheet: sheet, skip: used).map {
            LineTable(grid: $0.grid, header: $0.lines[0], rows: $0.lines, block: $0.kind)
        }
    }

    func edits(setting values: [String], row: Int, in t: LineTable, _ map: LineMap) throws -> [LineMap.Edit] {
        switch t.block {
        case nil:
            guard t.rows.indices.contains(row) else { throw DocumentFailure.changed }
            return [map.set(t.rows[row], try format(values))]
        case .list(let layout)?:
            guard t.rows.indices.contains(row) else { throw DocumentFailure.changed }
            return [map.set(t.rows[row], try layout.line(values, index: row))]
        case .form(let layout)?:
            guard row == 0, values.count == t.rows.count else { throw DocumentFailure.changed }
            return try values.indices.map { map.set(t.rows[$0], try layout.line(values[$0], field: $0)) }
        }
    }

    func edit(appending values: [String], to t: LineTable, _ map: LineMap) throws -> LineMap.Edit {
        switch t.block {
        case nil:
            let last = t.rows.last ?? (t.header + (isPipes ? 1 : 0))
            return map.insert(after: last, try format(values))
        case .list(let layout)?:
            guard let last = t.rows.last else { throw DocumentFailure.changed }
            return map.insert(after: last, try layout.line(values, index: t.rows.count))
        case .form?:
            throw DocumentFailure.unsupported
        }
    }

    func edit(removingLastOf t: LineTable, _ map: LineMap) throws -> LineMap.Edit {
        if case .form? = t.block { throw DocumentFailure.unsupported }
        guard let last = t.rows.last, last > 0 else { throw DocumentFailure.changed }
        return map.remove(last)
    }
}

enum LineStyle: Sendable {
    case tabs, pipes
    case delimited(Character)

    func cells(_ line: String) -> [String]? {
        switch self {
        case .tabs:
            return line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        case .pipes:
            var s = Substring(line.trimmingCharacters(in: .whitespaces))
            guard s.hasPrefix("|"), !s.contains("\\|") else { return nil }
            s.removeFirst()
            if s.hasSuffix("|") { s.removeLast() }
            return s.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        case .delimited(let d):
            var out: [String] = []
            var field = ""
            var quoted = false, wasQuoted = false
            var chars = Array(line)
            var i = 0
            while i < chars.count {
                let c = chars[i]
                if quoted {
                    if c == "\"" {
                        if i + 1 < chars.count && chars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
                    } else { field.append(c) }
                } else if c == "\"" && field.isEmpty && !wasQuoted {
                    quoted = true; wasQuoted = true
                } else if c == d {
                    out.append(field); field = ""; wasQuoted = false
                } else {
                    guard !wasQuoted else { return nil }   // text after a closing quote
                    field.append(c)
                }
                i += 1
            }
            guard !quoted else { return nil }               // a quoted line break: not supported
            out.append(field)
            chars.removeAll()
            return out
        }
    }

    func format(_ values: [String]) throws -> String {
        switch self {
        case .tabs:
            guard values.allSatisfy({ !$0.contains("\t") && !$0.contains(where: \.isNewline) }) else { throw DocumentFailure.invalid }
            return values.joined(separator: "\t")
        case .pipes:
            guard values.allSatisfy({ !$0.contains("|") && !$0.contains(where: \.isNewline) }) else { throw DocumentFailure.invalid }
            return "| " + values.joined(separator: " | ") + " |"
        case .delimited(let d):
            return try values.map { v in
                guard !v.contains(where: \.isNewline) else { throw DocumentFailure.invalid }
                let needs = v.contains(d) || v.contains("\"") || v.first?.isWhitespace == true || v.last?.isWhitespace == true
                return needs ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
            }.joined(separator: String(d))
        }
    }

    /// The tables in a text, in order.
    func tables(_ map: LineMap, sheet: String) -> [LineTable] {
        var out: [LineTable] = []
        var k = 0
        while k < map.count {
            let line = map.line(k)
            guard let header = headerCells(line), (2...26).contains(header.count),
                  header.allSatisfy({ !$0.isEmpty && !$0.hasSuffix(":") }) else { k += 1; continue }   // "Label:\tvalue" is a form
            var rowLines: [Int] = []
            var rows: [[String]] = []
            var next = k + 1
            var valid = true
            if case .pipes = self {
                guard next < map.count, let sep = cells(map.line(next)), sep.count == header.count,
                      sep.allSatisfy({ $0.range(of: #"^:?-{1,}:?$"#, options: .regularExpression) != nil }) else { k += 1; continue }
                next += 1
            }
            while next < map.count {
                let text = map.line(next)
                if continues(text) == false { break }
                guard var c = cells(text), c.count <= header.count else { valid = false; break }
                while c.count < header.count { c.append("") }
                rows.append(c)
                rowLines.append(next)
                next += 1
            }
            if valid {
                let name: String
                switch self {
                case .delimited: name = (sheet as NSString).deletingPathExtension
                default: name = "Table \(out.count + 1)"
                }
                out.append(LineTable(grid: GridTable(sheet: sheet, name: name, headers: header, rows: rows), header: k, rows: rowLines))
            }
            if case .delimited = self { break }     // a CSV file is one table
            k = next
        }
        return out
    }

    private func headerCells(_ line: String) -> [String]? {
        switch self {
        case .tabs: return line.contains("\t") ? cells(line) : nil
        default: return cells(line)
        }
    }

    /// Whether a line belongs to the table above it.
    private func continues(_ line: String) -> Bool {
        switch self {
        case .tabs: return !line.isEmpty
        case .pipes: return line.trimmingCharacters(in: .whitespaces).hasPrefix("|")
        case .delimited: return true
        }
    }
}

/// Edits on plain UTF-8 text (with or without a byte order mark).
private protocol PlainLineCodec: DocumentCodec {
    var style: LineStyle { get }
    var fileName: String { get }
}

private extension PlainLineCodec {
    func decode(_ data: Data) throws -> (bom: Bool, text: String) {
        let bom = data.starts(with: [0xEF, 0xBB, 0xBF])
        guard let s = String(data: bom ? data.dropFirst(3) : data, encoding: .utf8) else { throw DocumentFailure.unsupported }
        return (bom, s)
    }

    func encode(_ text: String, bom: Bool) -> Data { (bom ? Data([0xEF, 0xBB, 0xBF]) : Data()) + Data(text.utf8) }

    func located(_ data: Data, _ index: Int) throws -> (bom: Bool, map: LineMap, table: LineTable) {
        let (bom, text) = try decode(data)
        let map = LineMap(text)
        let tables = style.all(map, sheet: fileName)
        guard tables.indices.contains(index) else { throw DocumentFailure.changed }
        return (bom, map, tables[index])
    }

    func apply(_ edits: [LineMap.Edit], _ map: LineMap, bom: Bool) -> Data {
        let text = NSMutableString(string: map.text)
        for e in edits.sorted(by: { $0.range.location > $1.range.location }) { text.replaceCharacters(in: e.range, with: e.text) }
        return encode(text as String, bom: bom)
    }

    func tables(in data: Data) throws -> [GridTable] {
        style.all(LineMap(try decode(data).text), sheet: fileName).map(\.grid)
    }

    func set(_ values: [String], row: Int, table: Int, in data: Data) throws -> Data {
        let (bom, map, t) = try located(data, table)
        return apply(try style.edits(setting: values, row: row, in: t, map), map, bom: bom)
    }

    func append(_ values: [String], table: Int, in data: Data) throws -> Data {
        let (bom, map, t) = try located(data, table)
        return apply([try style.edit(appending: values, to: t, map)], map, bom: bom)
    }

    func removeLast(table: Int, in data: Data) throws -> Data {
        let (bom, map, t) = try located(data, table)
        return apply([try style.edit(removingLastOf: t, map)], map, bom: bom)
    }
}

extension LineStyle {
    var isPipes: Bool { if case .pipes = self { return true } else { return false } }
}

/// .csv (comma, or semicolon when the header uses it) and .tsv.
struct DelimitedCodec: PlainLineCodec {
    let tsv: Bool
    let fileName: String
    private var detected: Character = ","
    var style: LineStyle { .delimited(tsv ? "\t" : detected) }

    init(tsv: Bool, fileName: String) {
        self.tsv = tsv
        self.fileName = fileName
    }

    private func with(_ data: Data) -> DelimitedCodec {
        var c = self
        if !tsv {
            let end = data.firstIndex(where: { $0 == 10 || $0 == 13 }) ?? data.endIndex
            let header = String(decoding: data[data.startIndex..<end], as: UTF8.self)
            c.detected = header.contains(";") && !header.contains(",") ? ";" : ","
        }
        return c
    }

    func tables(in data: Data) throws -> [GridTable] { try PlainForwarder(base: with(data)).tables(in: data) }
    func set(_ values: [String], row: Int, table: Int, in data: Data) throws -> Data {
        try PlainForwarder(base: with(data)).set(values, row: row, table: table, in: data)
    }
    func append(_ values: [String], table: Int, in data: Data) throws -> Data {
        try PlainForwarder(base: with(data)).append(values, table: table, in: data)
    }
    func removeLast(table: Int, in data: Data) throws -> Data {
        try PlainForwarder(base: with(data)).removeLast(table: table, in: data)
    }
}

/// Runs the shared line logic with a fixed style.
private struct PlainForwarder: PlainLineCodec {
    let style: LineStyle
    let fileName: String
    init(base: DelimitedCodec) { style = base.style; fileName = base.fileName }
    init(style: LineStyle, fileName: String) { self.style = style; self.fileName = fileName }
}

/// .txt: tab-separated blocks separated by an empty line. .md: pipe tables.
struct TextCodec: DocumentCodec {
    enum Style: Sendable { case tabs, pipes }
    let style: Style
    let fileName: String

    private var base: PlainForwarder { PlainForwarder(style: style == .tabs ? .tabs : .pipes, fileName: fileName) }
    func tables(in data: Data) throws -> [GridTable] { try base.tables(in: data) }
    func set(_ values: [String], row: Int, table: Int, in data: Data) throws -> Data {
        try base.set(values, row: row, table: table, in: data)
    }
    func append(_ values: [String], table: Int, in data: Data) throws -> Data { try base.append(values, table: table, in: data) }
    func removeLast(table: Int, in data: Data) throws -> Data { try base.removeLast(table: table, in: data) }
}

/// .rtf: tab-separated blocks, as TextEdit writes them. A written line takes the character style
/// of the line it replaces (or the line above it). Saved again through the same Cocoa RTF writer TextEdit uses.
struct RTFCodec: DocumentCodec {
    let fileName: String
    private let style = LineStyle.tabs

    private func load(_ data: Data) throws -> (NSMutableAttributedString, [NSAttributedString.DocumentAttributeKey: Any]) {
        var attributes: NSDictionary?
        guard let s = NSMutableAttributedString(rtf: data, documentAttributes: &attributes) else { throw DocumentFailure.unsupported }
        var keyed: [NSAttributedString.DocumentAttributeKey: Any] = [:]
        for (k, v) in attributes ?? [:] { if let k = k as? String { keyed[.init(k)] = v } }
        keyed[.documentType] = NSAttributedString.DocumentType.rtf
        return (s, keyed)
    }

    private func located(_ data: Data, _ index: Int) throws -> (NSMutableAttributedString, [NSAttributedString.DocumentAttributeKey: Any], LineMap, LineTable) {
        let (s, attributes) = try load(data)
        let map = LineMap(s.string)
        let tables = style.all(map, sheet: fileName)
        guard tables.indices.contains(index) else { throw DocumentFailure.changed }
        return (s, attributes, map, tables[index])
    }

    /// Each edit takes the character style found at its own position (or the line it follows).
    private func apply(_ edits: [LineMap.Edit], to s: NSMutableAttributedString, _ attributes: [NSAttributedString.DocumentAttributeKey: Any]) throws -> Data {
        for e in edits.sorted(by: { $0.range.location > $1.range.location }) {
            let at = min(max(e.range.location - (e.range.length == 0 ? 1 : 0), 0), max(s.length - 1, 0))
            let style = s.length > 0 ? s.attributes(at: at, effectiveRange: nil) : [:]
            s.replaceCharacters(in: e.range, with: NSAttributedString(string: e.text, attributes: style))
        }
        guard let out = s.rtf(from: NSRange(location: 0, length: s.length), documentAttributes: attributes) else {
            throw DocumentFailure.changed
        }
        return out
    }

    func tables(in data: Data) throws -> [GridTable] {
        style.all(LineMap(try load(data).0.string), sheet: fileName).map(\.grid)
    }

    /// Saving goes through Cocoa's RTF writer, which drops headers, footers, footnotes and pictures it
    /// cannot read. Only RTF that Cocoa wrote itself (TextEdit) comes back whole, so only that is filled.
    func canWrite(_ data: Data) -> Bool {
        data.range(of: Data("\\cocoartf".utf8)) != nil
    }

    func set(_ values: [String], row: Int, table: Int, in data: Data) throws -> Data {
        let (s, a, map, t) = try located(data, table)
        return try apply(try style.edits(setting: values, row: row, in: t, map), to: s, a)
    }

    func append(_ values: [String], table: Int, in data: Data) throws -> Data {
        let (s, a, map, t) = try located(data, table)
        return try apply([try style.edit(appending: values, to: t, map)], to: s, a)
    }

    func removeLast(table: Int, in data: Data) throws -> Data {
        let (s, a, map, t) = try located(data, table)
        return try apply([try style.edit(removingLastOf: t, map)], to: s, a)
    }
}
