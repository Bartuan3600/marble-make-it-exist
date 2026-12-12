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

    func partPath(_ zip: ZipArchive) throws -> String { try part(zip) }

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

    func tables(in data: Data) throws -> [GridTable] {
        let (_, _, x, tables) = try all(data)
        return tables.map(\.grid) + blocks(x).map(\.block.grid)
    }

    /// A start tag without Word's paragraph and row identifiers, for an element we add.
    func freshTag(_ tag: [UInt8]) -> [UInt8] { fresh(tag) }
    func openTag(_ node: Int, _ x: XMLScan) -> [UInt8] { open(node, x) }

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
        if let b = try block(data, table) { return try setBlock(values, row: row, b) }
        var l = try located(data, table)
        guard l.rows.indices.contains(row + 1), values.count == l.grid.headers.count else { throw DocumentFailure.changed }
        let x = l.x
        let cells = x.children(l.rows[row + 1], named: "w:tc")
        var edits: [(range: Range<Int>, with: [UInt8])] = []
        for (column, (tc, v)) in zip(cells, values).enumerated() {
            // Unchanged cells stay as they are. A changed cell must hold one paragraph of plain text,
            // so nothing else in it (pictures, checkboxes, fields, more paragraphs) is lost, also on Undo.
            if l.grid.rows[safe: row]?[safe: column] == v { continue }
            let paragraphs = x.children(tc, named: "w:p")
            guard !x.nodes[tc].selfClosing, paragraphs.count <= 1,
                  paragraphs.allSatisfy({ paragraphText($0, x) != nil }) else { throw DocumentFailure.unsupported }
            edits.append((x.nodes[tc].openEnd..<x.nodes[tc].closeStart, try content(of: tc, x, value: v, newElement: false, keepStyle: true)))
        }
        try l.zip.write(l.path, splice(x.bytes, edits))
        return try l.zip.data()
    }

    func append(_ values: [String], table: Int, in data: Data) throws -> Data {
        if let b = try block(data, table) { return try appendBlock(values, b) }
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
        if let b = try block(data, table) {
            guard case .list = b.block.kind, b.paragraphs.count > 1, let last = b.paragraphs.last else { throw DocumentFailure.changed }
            var zip = b.zip
            try zip.write(b.path, splice(b.x.bytes, [(b.x.nodes[last].start..<b.x.nodes[last].end, [])]))
            return try zip.data()
        }
        var l = try located(data, table)
        guard l.rows.count > 1, let last = l.rows.last else { throw DocumentFailure.changed }
        try l.zip.write(l.path, splice(l.x.bytes, [(l.x.nodes[last].start..<l.x.nodes[last].end, [])]))
        return try l.zip.data()
    }
}

// MARK: Lists and forms in body paragraphs

extension WordCodec {
    struct Block {
        let zip: ZipArchive
        let path: String
        let x: XMLScan
        let block: FoundBlock
        /// <w:p> node of each item or field.
        let paragraphs: [Int]
    }

    private static let paragraphParts: Set<String> = ["w:pPr", "w:r", "w:proofErr"]
    private static let runParts: Set<String> = ["w:rPr", "w:t", "w:tab", "w:lastRenderedPageBreak"]

    /// A paragraph's text, or nil when it holds anything but plain runs (fields, links, images, breaks).
    func paragraphText(_ p: Int, _ x: XMLScan) -> String? {
        var text = ""
        for k in x.nodes[p].children {
            let name = x.nodes[k].name
            guard Self.paragraphParts.contains(name) else { return nil }
            guard name == "w:r" else { continue }
            for part in x.nodes[k].children {
                switch x.nodes[part].name {
                case "w:t": text += x.text(part)
                case "w:tab": text += "\t"
                case let other where Self.runParts.contains(other): continue
                default: return nil
                }
            }
        }
        return text
    }

    private func runText(_ r: Int, _ x: XMLScan) -> String {
        x.nodes[r].children.reduce(into: "") { text, part in
            if x.nodes[part].name == "w:t" { text += x.text(part) } else if x.nodes[part].name == "w:tab" { text += "\t" }
        }
    }

    func blocks(_ x: XMLScan) -> [(block: FoundBlock, paragraphs: [Int])] {
        guard let body = x.all(named: "w:body").first else { return [] }
        let kids = x.nodes[body].children
        let lines: [PlainLine?] = kids.map { k in
            guard x.nodes[k].name == "w:p", let text = paragraphText(k, x) else { return nil }
            let numId = x.child(k, named: "w:pPr").flatMap { x.child($0, named: "w:numPr") }
                .flatMap { x.child($0, named: "w:numId") }.flatMap { x.attribute($0, "w:val") }
            return PlainLine(text: text, numbering: numId)
        }
        return BlockFinder.blocks(lines, sheet: "Document").map { ($0, $0.lines.map { kids[$0] }) }
    }

    func block(_ data: Data, _ index: Int) throws -> Block? {
        let zip = try ZipArchive(data)
        let path = try partPath(zip)
        let x = try XMLScan(zip.read(path))
        let tableCount = try all(data).3.count
        guard index >= tableCount else { return nil }
        let found = blocks(x)
        guard found.indices.contains(index - tableCount) else { throw DocumentFailure.changed }
        return Block(zip: zip, path: path, x: x, block: found[index - tableCount].block, paragraphs: found[index - tableCount].paragraphs)
    }

    private func runStyle(_ r: Int, _ x: XMLScan) -> [UInt8] { x.child(r, named: "w:rPr").map { x.raw($0) } ?? [] }

    /// The paragraph with its first `keep` characters as they are and `text` after them in one run.
    func rewrite(_ p: Int, _ x: XMLScan, text: String, keep: Int, fresh newTag: Bool) throws -> [UInt8] {
        guard let old = paragraphText(p, x), old.prefix(keep) == text.prefix(keep) else { throw DocumentFailure.changed }
        var out = newTag ? freshTag(x.openTag(p)) : openTag(p, x)
        let pPr = x.child(p, named: "w:pPr")
        out += pPr.map { x.raw($0) } ?? []
        var count = 0
        var keptStyle: [UInt8]?
        var nextStyle: [UInt8]?
        for k in x.nodes[p].children where x.nodes[k].name != "w:pPr" {
            let name = x.nodes[k].name
            if name == "w:proofErr" { if count < keep { out += x.raw(k) }; continue }
            let t = runText(k, x)
            if count + t.count <= keep && !(t.isEmpty && count == keep) {
                out += x.raw(k)
                count += t.count
                keptStyle = runStyle(k, x)
                continue
            }
            if count < keep {
                guard !t.contains("\t") else { throw DocumentFailure.unsupported }
                let kept = String(t.prefix(keep - count))
                out += Array("<w:r>".utf8) + runStyle(k, x) + Array("<w:t xml:space=\"preserve\">\(XMLScan.escape(kept))</w:t></w:r>".utf8)
                count = keep
                keptStyle = runStyle(k, x)
            }
            if nextStyle == nil { nextStyle = runStyle(k, x) }
        }
        let rest = String(text.dropFirst(keep))
        guard !rest.contains("\t") else { throw DocumentFailure.invalid }
        if !rest.isEmpty {
            let style = nextStyle ?? keptStyle ?? pPr.flatMap { x.child($0, named: "w:rPr") }.map { x.raw($0) } ?? []
            out += Array("<w:r>".utf8) + style + Array("<w:t xml:space=\"preserve\">\(XMLScan.escape(rest))</w:t></w:r>".utf8)
        }
        out += Array("</w:p>".utf8)
        return out
    }

    func setBlock(_ values: [String], row: Int, _ b: Block) throws -> Data {
        var edits: [(range: Range<Int>, with: [UInt8])] = []
        let x = b.x
        switch b.block.kind {
        case .list(let layout):
            guard b.paragraphs.indices.contains(row) else { throw DocumentFailure.changed }
            let p = b.paragraphs[row]
            edits.append((x.nodes[p].start..<x.nodes[p].end, try rewrite(p, x, text: layout.line(values, index: row), keep: 0, fresh: false)))
        case .form(let layout):
            guard row == 0, values.count == b.paragraphs.count else { throw DocumentFailure.changed }
            for (c, p) in b.paragraphs.enumerated() {
                let text = try layout.line(values[c], field: c)
                guard let old = paragraphText(p, x) else { throw DocumentFailure.changed }
                if old == text { continue }                   // an unchanged field keeps its runs as they are
                // Keep every character both texts share at the start: the label's runs stay untouched.
                let keep = zip(old, text).prefix { $0 == $1 }.count
                edits.append((x.nodes[p].start..<x.nodes[p].end, try rewrite(p, x, text: text, keep: keep, fresh: false)))
            }
        }
        var zip = b.zip
        try zip.write(b.path, splice(x.bytes, edits))
        return try zip.data()
    }

    func appendBlock(_ values: [String], _ b: Block) throws -> Data {
        guard case .list(let layout) = b.block.kind, let last = b.paragraphs.last else { throw DocumentFailure.unsupported }
        let x = b.x
        let paragraph = try rewrite(last, x, text: layout.line(values, index: b.paragraphs.count), keep: 0, fresh: true)
        var zip = b.zip
        try zip.write(b.path, splice(x.bytes, [(x.nodes[last].end..<x.nodes[last].end, paragraph)]))
        return try zip.data()
    }
}
