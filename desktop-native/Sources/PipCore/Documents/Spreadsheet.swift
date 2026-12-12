import Foundation

/// .xlsx: each worksheet is one table. Row 1 holds the headers (contiguous from column A).
/// Writes go into the worksheet XML only, as plain numbers or inline strings, keeping each cell's style.
/// Rows that hold a formula in the written columns are refused. Shared strings and other parts are untouched.
struct SpreadsheetCodec: DocumentCodec {
    private struct Sheet { let name: String; let path: String }

    private struct Book {
        var zip: ZipArchive
        let sheets: [Sheet]
        let shared: [String]
        let dateStyles: Set<Int>
    }

    private func book(_ data: Data) throws -> Book {
        let zip = try ZipArchive(data)
        func rels(of part: String) throws -> [(type: String, target: String, id: String)] {
            let dir = (part as NSString).deletingLastPathComponent
            let file = (part as NSString).lastPathComponent
            let path = (dir.isEmpty ? "" : dir + "/") + "_rels/" + file + ".rels"
            guard zip.contains(path) else { return [] }
            let x = try XMLScan(zip.read(path))
            return x.all(named: "Relationship").compactMap { r in
                guard let type = x.attribute(r, "Type"), let target = x.attribute(r, "Target") else { return nil }
                return (type, resolve(target, from: dir), x.attribute(r, "Id") ?? "")
            }
        }
        let root = try rels(of: "").first { $0.type.hasSuffix("/officeDocument") }?.target ?? "xl/workbook.xml"
        guard zip.contains(root) else { throw DocumentFailure.unsupported }
        let bookRels = try rels(of: root)
        func target(_ suffix: String) -> String? { bookRels.first { $0.type.hasSuffix(suffix) }?.target }
        var byID: [String: String] = [:]
        for r in bookRels where r.type.hasSuffix("/worksheet") { byID[r.id] = r.target }
        let w = try XMLScan(zip.read(root))
        let sheets: [Sheet] = w.all(named: "sheet").compactMap { s in
            guard let name = w.attribute(s, "name"), let id = w.attribute(s, ":id"), let path = byID[id], zip.contains(path) else { return nil }
            return Sheet(name: name, path: path)
        }

        var shared: [String] = []
        if let path = target("/sharedStrings"), zip.contains(path) {
            let x = try XMLScan(zip.read(path))
            shared = x.all(named: "si").map { si in
                x.descendants(si, named: "t", skipping: ["rPh"]).map { x.text($0) }.joined()
            }
        }

        var dateStyles = Set<Int>()
        if let path = target("/styles"), zip.contains(path) {
            let x = try XMLScan(zip.read(path))
            var custom: [Int: String] = [:]
            for f in x.all(named: "numFmt") {
                if let id = x.attribute(f, "numFmtId").flatMap(Int.init), let code = x.attribute(f, "formatCode") { custom[id] = code }
            }
            if let xfs = x.all(named: "cellXfs").first {
                for (index, xf) in x.children(xfs, named: "xf").enumerated() {
                    guard let id = x.attribute(xf, "numFmtId").flatMap(Int.init) else { continue }
                    if Self.isDate(id: id, code: custom[id]) { dateStyles.insert(index) }
                }
            }
        }
        return Book(zip: zip, sheets: sheets, shared: shared, dateStyles: dateStyles)
    }

    private func resolve(_ target: String, from dir: String) -> String {
        if target.hasPrefix("/") { return String(target.dropFirst()) }
        var parts = dir.isEmpty ? [] : dir.split(separator: "/").map(String.init)
        for p in target.split(separator: "/") {
            if p == ".." { if !parts.isEmpty { parts.removeLast() } } else if p != "." { parts.append(String(p)) }
        }
        return parts.joined(separator: "/")
    }

    static func isDate(id: Int, code: String?) -> Bool {
        if (14...22).contains(id) || (27...36).contains(id) || (45...47).contains(id) || (50...58).contains(id) { return true }
        guard let code, id >= 164 else { return false }
        var plain = ""
        var inQuote = false, inBracket = false
        for c in code.lowercased() {
            if c == "\"" { inQuote.toggle(); continue }
            if inQuote { continue }
            if c == "[" { inBracket = true; continue }
            if c == "]" { inBracket = false; continue }
            if !inBracket { plain.append(c) }
        }
        return plain.contains("d") || plain.contains("y")
    }

    // MARK: One worksheet

    private struct Cells {
        let x: XMLScan
        let sheetData: Int
        /// Physical row number (1-based) → <row> node.
        let rows: [Int: Int]
        /// Row number → column (0-based) → <c> node.
        let cells: [Int: [Int: Int]]
    }

    private func cells(_ bytes: [UInt8]) throws -> Cells {
        let x = try XMLScan(bytes)
        guard let data = x.all(named: "sheetData").first else { throw DocumentFailure.unsupported }
        var rows: [Int: Int] = [:]
        var cells: [Int: [Int: Int]] = [:]
        for r in x.children(data, named: "row") {
            guard let n = x.attribute(r, "r").flatMap(Int.init), n >= 1, rows[n] == nil else { throw DocumentFailure.unsupported }
            rows[n] = r
            var line: [Int: Int] = [:]
            for c in x.children(r, named: "c") {
                guard let ref = x.attribute(c, "r"), let (col, row) = Self.reference(ref), row == n, line[col] == nil else {
                    throw DocumentFailure.unsupported
                }
                line[col] = c
            }
            cells[n] = line
        }
        return Cells(x: x, sheetData: data, rows: rows, cells: cells)
    }

    static func reference(_ ref: String) -> (Int, Int)? {
        var col = 0
        var digits = ""
        for c in ref {
            if let a = c.asciiValue, (65...90).contains(a) {
                guard digits.isEmpty else { return nil }
                col = col * 26 + Int(a - 64)
            } else if c.isASCII, c.isNumber { digits.append(c) } else { return nil }
        }
        guard col > 0, col <= 16_384, let row = Int(digits), row > 0 else { return nil }
        return (col - 1, row)
    }

    static func column(_ index: Int) -> String {
        var n = index + 1
        var s = ""
        while n > 0 {
            let r = (n - 1) % 26
            s = String(UnicodeScalar(UInt8(65 + r))) + s
            n = (n - 1) / 26
        }
        return s
    }

    private func value(_ c: Int, _ x: XMLScan, _ book: Book) -> String {
        let type = x.attribute(c, "t") ?? "n"
        let v = x.child(c, named: "v").map { x.text($0) } ?? ""
        switch type {
        case "s": return Int(v).flatMap { book.shared.indices.contains($0) ? book.shared[$0] : nil } ?? ""
        case "inlineStr": return x.child(c, named: "is").map { x.descendants($0, named: "t", skipping: ["rPh"]).map { x.text($0) }.joined() } ?? ""
        case "b": return v == "1" ? "TRUE" : v == "0" ? "FALSE" : v
        case "n":
            if let s = x.attribute(c, "s").flatMap(Int.init), book.dateStyles.contains(s), let d = Double(v), let date = Self.date(d) {
                return date
            }
            return v
        default: return v
        }
    }

    /// An Excel serial day (1900 system) as yyyy-mm-dd, for whole days only.
    static func date(_ serial: Double) -> String? {
        guard serial >= 1, serial < 2_958_466, serial == serial.rounded() else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let base = DateComponents(calendar: calendar, year: 1899, month: 12, day: 30).date!
        guard let d = calendar.date(byAdding: .day, value: Int(serial), to: base) else { return nil }
        let p = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
    }

    private func grid(_ sheet: Sheet, _ book: Book) throws -> GridTable? {
        let c = try cells(book.zip.read(sheet.path))
        var headers: [String] = []
        let first = c.cells[1] ?? [:]
        while let node = first[headers.count] {
            let h = value(node, c.x, book)
            guard !h.isEmpty else { break }
            headers.append(h)
        }
        guard (2...26).contains(headers.count) else { return nil }
        let width = headers.count
        func row(_ n: Int) -> [String] {
            let line = c.cells[n] ?? [:]
            return (0..<width).map { col in line[col].map { value($0, c.x, book) } ?? "" }
        }
        // A row is physical when it has a cell in the table's columns, even an empty, formatted one:
        // like an empty line in a CSV file, it is a row the person prepared.
        let last = c.cells.filter { $0.key >= 2 && $0.value.keys.contains { $0 < width } }.keys.max() ?? 1
        guard last - 1 <= FileTable.maxRows else { throw DocumentFailure.unsupported }
        return GridTable(sheet: sheet.name, name: sheet.name, headers: headers, rows: last >= 2 ? (2...last).map(row) : [])
    }

    private func located(_ data: Data, _ index: Int) throws -> (Book, Sheet, GridTable) {
        let b = try book(data)
        var found: [(Sheet, GridTable)] = []
        for s in b.sheets { if let g = try grid(s, b) { found.append((s, g)) } }
        guard found.indices.contains(index) else { throw DocumentFailure.changed }
        return (b, found[index].0, found[index].1)
    }

    func tables(in data: Data) throws -> [GridTable] {
        let b = try book(data)
        return try b.sheets.compactMap { try grid($0, b) }
    }

    func set(_ values: [String], row: Int, table: Int, in data: Data) throws -> Data {
        var (b, sheet, g) = try located(data, table)
        guard values.count == g.headers.count, row >= 0 else { throw DocumentFailure.invalid }
        let n = row + 2
        let c = try cells(b.zip.read(sheet.path))
        let x = c.x
        let existing = c.cells[n] ?? [:]
        var parts: [(col: Int, bytes: [UInt8])] = []
        for (col, node) in existing where col >= values.count { parts.append((col, x.raw(node))) }
        for (col, v) in values.enumerated() {
            let old = existing[col]
            if let old, x.child(old, named: "f") != nil { throw DocumentFailure.unsupported }
            // A new cell takes the format of the nearest cell above it in the same column.
            let style = old.flatMap { x.attribute($0, "s") } ?? (old == nil && !v.isEmpty ? inherited(col, below: n, c) : nil)
            let ref = Self.column(col) + String(n)
            let s = style.map { " s=\"\(XMLScan.escape($0))\"" } ?? ""
            if v.isEmpty {
                if style != nil { parts.append((col, Array("<c r=\"\(ref)\"\(s)/>".utf8))) }
            } else if Self.plainNumber(v), !(style.flatMap(Int.init).map(b.dateStyles.contains) ?? false) {
                parts.append((col, Array("<c r=\"\(ref)\"\(s)><v>\(v)</v></c>".utf8)))
            } else {
                guard !v.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\t" }) else { throw DocumentFailure.invalid }
                parts.append((col, Array("<c r=\"\(ref)\"\(s) t=\"inlineStr\"><is><t xml:space=\"preserve\">\(XMLScan.escape(v))</t></is></c>".utf8)))
            }
        }
        let content = parts.sorted { $0.col < $1.col }.flatMap(\.bytes)
        var edits: [(range: Range<Int>, with: [UInt8])] = []
        if let r = c.rows[n] {
            let node = x.nodes[r]
            let attributes = XMLScan.attributes(x.openTag(r))
            if content.isEmpty && Set(attributes.keys).isSubset(of: ["r", "spans"]) {
                edits.append((node.start..<node.end, []))           // a row only we filled: remove it again
            } else if node.selfClosing {
                var open = x.openTag(r)
                open.removeLast(2)                                // "/>"
                while open.last == UInt8(ascii: " ") { open.removeLast() }
                edits.append((node.start..<node.end, open + Array(">".utf8) + content + Array("</row>".utf8)))
            } else {
                edits.append((node.openEnd..<node.closeStart, content))
            }
        } else if !content.isEmpty {
            let element = Array("<row r=\"\(n)\">".utf8) + content + Array("</row>".utf8)
            let after = c.rows.keys.filter { $0 > n }.min().map { x.nodes[c.rows[$0]!].start }
            let sd = x.nodes[c.sheetData]
            if let after {
                edits.append((after..<after, element))
            } else if sd.selfClosing {
                var open = x.openTag(c.sheetData)
                open.removeLast(2)
                while open.last == UInt8(ascii: " ") { open.removeLast() }
                edits.append((sd.start..<sd.end, open + Array(">".utf8) + element + Array("</sheetData>".utf8)))
            } else {
                edits.append((sd.closeStart..<sd.closeStart, element))
            }
        }
        _ = g
        try b.zip.write(sheet.path, splice(x.bytes, edits))
        return try b.zip.data()
    }

    private func inherited(_ col: Int, below n: Int, _ c: Cells) -> String? {
        for r in stride(from: n - 1, through: 2, by: -1) {
            if let cell = c.cells[r]?[col], let s = c.x.attribute(cell, "s") { return s }
        }
        return nil
    }

    var sparse: Bool { true }

    /// Digits we can store as a number and read back as the same text.
    static func plainNumber(_ v: String) -> Bool {
        v.count <= 15 && v.range(of: #"^-?(0|[1-9][0-9]*)(\.[0-9]*[1-9])?$"#, options: .regularExpression) != nil
    }

    func append(_ values: [String], table: Int, in data: Data) throws -> Data {
        let (_, _, g) = try located(data, table)
        return try set(values, row: g.rows.count, table: table, in: data)
    }

    /// Remove the last row's cells in the table's columns, and the row itself when nothing else is in it.
    func removeLast(table: Int, in data: Data) throws -> Data {
        var (b, sheet, g) = try located(data, table)
        guard !g.rows.isEmpty else { throw DocumentFailure.changed }
        let n = g.rows.count + 1
        let c = try cells(b.zip.read(sheet.path))
        let x = c.x
        guard let r = c.rows[n] else { throw DocumentFailure.changed }
        let width = g.headers.count
        let mine = (c.cells[n] ?? [:]).filter { $0.key < width }.map(\.value)
        let others = x.children(r, named: "c").filter { !mine.contains($0) }
        let attributes = XMLScan.attributes(x.openTag(r))
        let edit: (range: Range<Int>, with: [UInt8])
        if others.isEmpty && x.nodes[r].children.count == mine.count && Set(attributes.keys).isSubset(of: ["r", "spans"]) {
            edit = (x.nodes[r].start..<x.nodes[r].end, [])
        } else {
            edit = (x.nodes[r].openEnd..<x.nodes[r].closeStart, x.nodes[r].children.filter { !mine.contains($0) }.flatMap { x.raw($0) })
        }
        try b.zip.write(sheet.path, splice(x.bytes, [edit]))
        return try b.zip.data()
    }
}
