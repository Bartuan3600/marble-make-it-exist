import Foundation

// Lists and forms in text, Markdown, RTF and Word files, as tables for the same engine.
//
// A list is a run of items with the same marker, each split into the same number of parts by one
// separator: "- INV-101 · Birch & Co · €120.00". One example item teaches which source column goes
// into which part; the engine then adds the other items. Word's own numbered and bulleted paragraphs
// count as markers too.
//
// A form is a run of "Label: value" lines. It is one record. When the person types a source ID into one
// field, the empty fields ("" or "____") are completed from that source row, matched by label.

/// One line of text, or one Word paragraph. `numbering` is Word's list id for a numbered paragraph.
struct PlainLine {
    let text: String
    var numbering: String? = nil
}

struct ListLayout {
    enum Marker: Equatable { case bullet(Character), number(Character), word }
    let indent: String
    let marker: Marker
    let separator: String
    let start: Int

    static let separators = [" · ", " — ", " – ", " | ", " - ", "; ", ", ", ": ", "\t"]

    /// The text of item `index` (from 0). For Word's own lists only the body: Word draws the marker.
    func line(_ values: [String], index: Int) throws -> String {
        guard values.allSatisfy({ !$0.contains(separator) && !$0.contains(where: \.isNewline) }) else {
            throw DocumentFailure.invalid
        }
        let body = values.joined(separator: separator)
        switch marker {
        case .bullet(let c): return indent + String(c) + " " + body
        case .number(let suffix): return indent + String(start + index) + String(suffix) + " " + body
        case .word: return body
        }
    }
}

struct FormLayout {
    /// Per field: indent, label and colon, exactly as in the file.
    let labels: [String]
    /// Per field: the space between the colon and the value now in the file.
    let gaps: [String]

    /// The new text of field `index`. A blank value ("", "  ", " ____") is written exactly as given, so
    /// Undo puts back what was there; a real value goes after the field's own gap, or one space.
    func line(_ value: String, field index: Int) throws -> String {
        guard !value.contains(where: \.isNewline) else { throw DocumentFailure.invalid }
        if blankField(value) { return labels[index] + value }
        return labels[index] + (gaps[index].isEmpty ? " " : gaps[index]) + value
    }
}

struct FoundBlock {
    enum Kind { case list(ListLayout), form(FormLayout) }
    let grid: GridTable
    /// Line (or paragraph) index of each item; for a form, of each field.
    let lines: [Int]
    let kind: Kind
}

enum BlockFinder {
    private struct Item { let indent: String; let marker: ListLayout.Marker; let number: Int; let body: String }

    private static func item(_ line: PlainLine) -> Item? {
        if line.numbering != nil { return Item(indent: "", marker: .word, number: 1, body: line.text) }
        let chars = Array(line.text)
        var i = 0
        while i < chars.count, chars[i] == " " || chars[i] == "\t" { i += 1 }
        let indent = String(chars[..<i])
        guard i < chars.count else { return nil }
        if "-*•+".contains(chars[i]), i + 1 < chars.count, chars[i + 1] == " " {
            return Item(indent: indent, marker: .bullet(chars[i]), number: 0, body: String(chars[(i + 2)...]))
        }
        var j = i
        while j < chars.count, chars[j].isASCII, chars[j].isNumber, j - i < 4 { j += 1 }
        if j > i, j + 1 < chars.count, chars[j] == "." || chars[j] == ")", chars[j + 1] == " ",
           let n = Int(String(chars[i..<j])) {
            return Item(indent: indent, marker: .number(chars[j]), number: n, body: String(chars[(j + 2)...]))
        }
        return nil
    }

    /// "  Label:  value" → ("  Label:", "Label", "  ", "value"). A blank rest stays whole as the value.
    private static func field(_ text: String) -> (prefix: String, label: String, gap: String, value: String)? {
        let chars = Array(text)
        var i = 0
        while i < chars.count, chars[i] == " " || chars[i] == "\t" { i += 1 }
        guard i < chars.count, chars[i].isLetter, let colon = chars[i...].firstIndex(of: ":") else { return nil }
        let label = String(chars[i..<colon]).trimmingCharacters(in: .whitespaces)
        guard (1...40).contains(label.count), label.first?.isLetter == true,
              label.allSatisfy({ $0.isLetter || $0.isNumber || " #.-/()".contains($0) }),
              !(colon + 2 < chars.count && chars[colon + 1] == "/" && chars[colon + 2] == "/") else { return nil }
        var v = colon + 1
        while v < chars.count, chars[v] == " " || chars[v] == "\t" { v += 1 }
        let rest = String(chars[(colon + 1)...])
        let gap = String(chars[(colon + 1)..<v])
        return (String(chars[...colon]), label, gap, blankField(rest) ? rest : String(chars[v...]))
    }

    /// Lists and forms among `lines`. A nil line (or one in `skip`) ends a block and is never part of one.
    static func blocks(_ lines: [PlainLine?], sheet: String, skip: Set<Int> = []) -> [FoundBlock] {
        var out: [FoundBlock] = []
        var lists = 0, forms = 0
        var k = 0
        func usable(_ i: Int) -> PlainLine? { i < lines.count && !skip.contains(i) ? lines[i] : nil }
        while k < lines.count {
            guard let line = usable(k) else { k += 1; continue }
            if let first = item(line) {
                var items = [first]
                var next = k + 1
                while let l = usable(next), let it = item(l), it.marker == first.marker, it.indent == first.indent,
                      it.marker != .word || l.numbering == line.numbering {
                    items.append(it)
                    next += 1
                }
                if let separator = ListLayout.separators.first(where: { first.body.contains($0) }) {
                    let parts = items.map { $0.body.components(separatedBy: separator) }
                    let width = parts[0].count
                    if (2...26).contains(width), parts.allSatisfy({ $0.count == width }) {
                        lists += 1
                        let layout = ListLayout(indent: first.indent, marker: first.marker, separator: separator, start: first.number)
                        let grid = GridTable(sheet: sheet, name: "List \(lists)",
                                             headers: (1...width).map { "Part \($0)" }, rows: parts)
                        out.append(FoundBlock(grid: grid, lines: Array(k..<next), kind: .list(layout)))
                    }
                }
                k = next
                continue
            }
            if field(line.text) != nil {
                var fields: [(prefix: String, label: String, gap: String, value: String)] = []
                var next = k
                while let l = usable(next), item(l) == nil, let f = field(l.text) {
                    fields.append(f)
                    next += 1
                }
                let labels = fields.map { $0.label.lowercased() }
                if (2...26).contains(fields.count), Set(labels).count == labels.count {
                    forms += 1
                    var grid = GridTable(sheet: sheet, name: "Form \(forms)", headers: fields.map(\.label), rows: [fields.map(\.value)])
                    grid.completes = true
                    out.append(FoundBlock(grid: grid, lines: Array(k..<next), kind: .form(FormLayout(labels: fields.map(\.prefix), gaps: fields.map(\.gap)))))
                }
                k = next
                continue
            }
            k += 1
        }
        return out
    }
}
