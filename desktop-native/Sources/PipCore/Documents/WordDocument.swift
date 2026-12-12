import Foundation

/// .docx: each top-level table in the main document is one table. Row 1 holds the headers.
/// A written cell keeps its cell and paragraph properties and the character style already there.
/// Tables with merged cells, nested tables or content controls in a written cell are refused.
struct WordCodec: DocumentCodec {
    private struct Located {
        var zip: ZipArchive
        let path: String
        let x: XMLScan
        let table: Int          // <w:tbl> node
        let rows: [Int]         // <w:tr> nodes, header first
        let grid: GridTable
    }

    private func part(_ zip: ZipArchive) throws -> String {
        if zip.contains("_rels/.rels") {
            let x = try XMLScan(zip.read("_rels/.rels"))
            for r in x.all(named: "Relationship") where x.attribute(r, "Type")?.hasSuffix("/officeDocument") == true {
                if let t = x.attribute(r, "Target") { return t.hasPrefix("/") ? String(t.dropFirst()) : t }
            }
        }
        return "word/document.xml"
    }

    private func cellText(_ tc: Int, _ x: XMLScan) -> String {
        x.children(tc, named: "w:p")
            .map { p in x.descendants(p, named: "w:t").map { x.text($0) }.joined() }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private func all(_ data: Data) throws -> (ZipArchive, String, XMLScan, [(table: Int, rows: [Int], grid: GridTable)]) {
        let zip = try ZipArchive(data)
        let path = try part(zip)
        guard zip.contains(path) else { throw DocumentFailure.unsupported }
        let x = try XMLScan(zip.read(path))
        var out: [(Int, [Int], GridTable)] = []
        for (position, t) in x.all(named: "w:tbl").filter({ !x.hasAncestor($0, named: "w:tbl") }).enumerated() {
            let rows = x.children(t, named: "w:tr")
            guard let header = rows.first else { continue }
            let headers = x.children(header, named: "w:tc").map { cellText($0, x) }
            guard (2...26).contains(headers.count), headers.allSatisfy({ !$0.isEmpty }) else { continue }
            var valid = true
            var data: [[String]] = []
            for r in rows {
                let cells = x.children(r, named: "w:tc")
                let merged = cells.contains { tc in
                    x.child(tc, named: "w:tcPr").map { !x.children($0, named: "w:gridSpan").isEmpty || !x.children($0, named: "w:vMerge").isEmpty } ?? false
                }
                guard cells.count == headers.count, !merged else { valid = false; break }
                if r != header { data.append(cells.map { cellText($0, x) }) }
            }
            guard valid, data.count <= FileTable.maxRows else { continue }
            out.append((t, rows, GridTable(sheet: "Document", name: "Table \(position + 1)", headers: headers, rows: data)))
        }
        return (zip, path, x, out)
    }

    private func located(_ data: Data, _ index: Int) throws -> Located {
        let (zip, path, x, tables) = try all(data)
        guard tables.indices.contains(index) else { throw DocumentFailure.changed }
        let t = tables[index]
        return Located(zip: zip, path: path, x: x, table: t.table, rows: t.rows, grid: t.grid)
    }

    func tables(in data: Data) throws -> [GridTable] { try all(data).3.map(\.grid) }

    /// A start tag without Word's paragraph and row identifiers, for an element we add.
    private func fresh(_ tag: [UInt8]) -> [UInt8] {
        var s = String(decoding: tag, as: UTF8.self)
        for name in ["w14:paraId", "w14:textId", "w:rsidR", "w:rsidRPr", "w:rsidTr", "w:rsidRDefault", "w:rsidP"] {
            s = s.replacingOccurrences(of: #"\s+\#(name)="[^"]*""#, with: "", options: .regularExpression)
        }
        if s.hasSuffix("/>") { s = String(s.dropLast(2)).trimmingCharacters(in: .whitespaces) + ">" }
        return Array(s.utf8)
    }

    private func open(_ node: Int, _ x: XMLScan) -> [UInt8] {
        var tag = x.openTag(node)
        if x.nodes[node].selfClosing {
            tag.removeLast(2)
            while tag.last == UInt8(ascii: " ") { tag.removeLast() }
            tag.append(UInt8(ascii: ">"))
        }
        return tag
    }

    /// New content for one cell: its properties, its first paragraph's properties, one run with the text.
    private func content(of tc: Int, _ x: XMLScan, value: String, newElement: Bool, keepStyle: Bool) throws -> [UInt8] {
        let kids = x.nodes[tc].children
        guard kids.allSatisfy({ ["w:tcPr", "w:p"].contains(x.nodes[$0].name) }) else { throw DocumentFailure.unsupported }
        guard !value.unicodeScalars.contains(where: { $0.value < 0x20 }) else { throw DocumentFailure.invalid }
        var out = x.child(tc, named: "w:tcPr").map { x.raw($0) } ?? []
        let p = x.child(tc, named: "w:p")
        let pPr = p.flatMap { x.child($0, named: "w:pPr") }
        out += p.map { newElement ? fresh(x.openTag($0)) : open($0, x) } ?? Array("<w:p>".utf8)
        out += pPr.map { x.raw($0) } ?? []
        if !value.isEmpty {
            var rPr: [UInt8] = []
            if keepStyle {
                if let run = x.descendants(tc, named: "w:r").first, let r = x.child(run, named: "w:rPr") { rPr = x.raw(r) }
                else if let pPr, let r = x.child(pPr, named: "w:rPr") { rPr = x.raw(r) }
            }
            out += Array("<w:r>".utf8) + rPr + Array("<w:t xml:space=\"preserve\">\(XMLScan.escape(value))</w:t></w:r>".utf8)
        }
        out += Array("</w:p>".utf8)
        return out
    }

    func set(_ values: [String], row: Int, table: Int, in data: Data) throws -> Data {
        var l = try located(data, table)
        guard l.rows.indices.contains(row + 1), values.count == l.grid.headers.count else { throw DocumentFailure.changed }
        let x = l.x
        let cells = x.children(l.rows[row + 1], named: "w:tc")
        var edits: [(range: Range<Int>, with: [UInt8])] = []
        for (tc, v) in zip(cells, values) {
            guard !x.nodes[tc].selfClosing else { throw DocumentFailure.unsupported }
            edits.append((x.nodes[tc].openEnd..<x.nodes[tc].closeStart, try content(of: tc, x, value: v, newElement: false, keepStyle: true)))
        }
        try l.zip.write(l.path, splice(x.bytes, edits))
        return try l.zip.data()
    }

    func append(_ values: [String], table: Int, in data: Data) throws -> Data {
        var l = try located(data, table)
        let x = l.x
        guard values.count == l.grid.headers.count, let model = l.rows.last else { throw DocumentFailure.changed }
        let fromHeader = l.rows.count == 1
        var row = fresh(x.openTag(model))
        if !fromHeader, let trPr = x.child(model, named: "w:trPr") { row += x.raw(trPr) }
        for (tc, v) in zip(x.children(model, named: "w:tc"), values) {
            row += fresh(x.openTag(tc)) + (try content(of: tc, x, value: v, newElement: true, keepStyle: !fromHeader)) + Array("</w:tc>".utf8)
        }
        row += Array("</w:tr>".utf8)
        let at = x.nodes[model].end
        try l.zip.write(l.path, splice(x.bytes, [(at..<at, row)]))
        return try l.zip.data()
    }

    func removeLast(table: Int, in data: Data) throws -> Data {
        var l = try located(data, table)
        guard l.rows.count > 1, let last = l.rows.last else { throw DocumentFailure.changed }
        try l.zip.write(l.path, splice(l.x.bytes, [(l.x.nodes[last].start..<l.x.nodes[last].end, [])]))
        return try l.zip.data()
    }
}
