import Foundation

// Saved document files as tables for the shared table engine (`TableBatch`).
// Only files the person names explicitly take part. Reads parse the saved file; a write
// rechecks the whole table, replaces the file atomically and reads it back.

/// One table found in a file. `rows` are the physical data rows, each as wide as `headers`.
struct GridTable: Equatable {
    var sheet: String
    var name: String
    var headers: [String]
    var rows: [[String]]
    /// A form: one record whose empty fields may be completed (see `BlockFinder`).
    var completes = false
}

/// A file format that can list its tables and edit one data row, touching nothing else.
protocol DocumentCodec: Sendable {
    func tables(in data: Data) throws -> [GridTable]
    /// Replace physical data row `row` (0-based, below the header) of table `table`.
    func set(_ values: [String], row: Int, table: Int, in data: Data) throws -> Data
    /// Add a data row at the end of table `table`.
    func append(_ values: [String], table: Int, in data: Data) throws -> Data
    /// Remove the last data row of table `table`. Only called for a blank row this adapter added.
    func removeLast(table: Int, in data: Data) throws -> Data
    /// `set` can write any row number, creating it when needed (worksheets). Then `append` is not used.
    var sparse: Bool { get }
}

extension DocumentCodec {
    var sparse: Bool { false }
}

public enum DocumentFailure: Error, Equatable {
    /// Not a format we read, or a file feature we refuse (formulas in the row, merged cells, ZIP64…).
    case unsupported
    /// The file or table is not as expected: changed, missing or unreadable.
    case changed
    /// The file is open in Office or LibreOffice (a lock file exists). Close it, then approve again.
    case openElsewhere
    /// The written row did not read back exactly.
    case unverified
    case invalid
}

/// A table in one saved file. Writable for the formats that support writes.
public struct FileTable: TableWriter {
    public let url: URL
    let codec: any DocumentCodec
    public let sheet: String
    public let table: String
    /// Physical rows when the adapter was made. Blank rows this adapter appends past them are removed again.
    let keep: Int
    /// Empty slots offered below the table, so a file without empty rows can still take new rows.
    let slots: Int
    public let isWritable: Bool
    /// A form: the engine completes its one record instead of adding rows.
    public let completesRows: Bool

    static let maxBytes = 8 << 20
    static let maxRows = 2_000

    init(url: URL, codec: any DocumentCodec, sheet: String, table: String, writable: Bool, slots: Int) throws {
        self.url = url.standardizedFileURL
        self.codec = codec
        self.sheet = sheet
        self.table = table
        self.isWritable = writable
        let (_, found, _) = try Self.load(self.url, codec: codec, sheet: sheet, table: table)
        keep = found.rows.count
        completesRows = found.completes
        self.slots = writable && !found.completes ? slots : 0
    }

    private static func load(_ url: URL, codec: any DocumentCodec, sheet: String, table: String)
        throws -> (data: Data, table: GridTable, index: Int) {
        guard let data = try? Data(contentsOf: url, options: .uncached) else { throw DocumentFailure.changed }
        guard data.count <= maxBytes else { throw DocumentFailure.unsupported }
        let tables = try codec.tables(in: data)
        guard let index = tables.firstIndex(where: { $0.sheet == sheet && $0.name == table }) else {
            throw DocumentFailure.changed
        }
        let t = tables[index]
        guard t.rows.count <= maxRows, t.rows.allSatisfy({ $0.count == t.headers.count }) else {
            throw DocumentFailure.unsupported
        }
        return (data, t, index)
    }

    private func state(_ t: GridTable) -> TableState {
        let blank = [String](repeating: "", count: t.headers.count)
        var rows = t.rows
        while rows.count < keep + slots { rows.append(blank) }
        return TableState(documentID: url.path, sheet: sheet, table: table, headers: t.headers, rows: rows)
    }

    public func read() throws -> TableState {
        state(try Self.load(url, codec: codec, sheet: sheet, table: table).table)
    }

    /// Office and LibreOffice keep a lock file next to a document they have open. Writing under an
    /// open editor would be lost or overwritten at its next save, so refuse.
    func openElsewhere() -> Bool {
        let dir = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        var locks = ["~$" + name, ".~lock." + name + "#"]
        if name.count > 2 { locks.append("~$" + name.dropFirst(2)) }
        return locks.contains { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
    }

    public func replace(row: Int, expected: TableState, with values: [String]) throws {
        guard isWritable else { throw DocumentFailure.unsupported }
        guard row >= 2, expected.documentID == url.path, expected.sheet == sheet, expected.table == table,
              expected.rows.indices.contains(row - 2), values.count == expected.headers.count else {
            throw DocumentFailure.invalid
        }
        guard !openElsewhere() else { throw DocumentFailure.openElsewhere }
        let (original, found, index) = try Self.load(url, codec: codec, sheet: sheet, table: table)
        guard state(found) == expected else { throw DocumentFailure.changed }
        var data = original

        let target = row - 2
        let blank = [String](repeating: "", count: found.headers.count)
        if target < found.rows.count || codec.sparse {
            data = try codec.set(values, row: target, table: index, in: data)
        } else {
            for _ in found.rows.count..<target { data = try codec.append(blank, table: index, in: data) }
            data = try codec.append(values, table: index, in: data)
        }
        // Drop blank rows this adapter added at the end, so Undo leaves the file as it was.
        while true {
            let tables = try codec.tables(in: data)
            guard tables.indices.contains(index) else { throw DocumentFailure.changed }
            let t = tables[index]
            guard t.rows.count > keep, t.rows.last == blank else { break }
            data = try codec.removeLast(table: index, in: data)
        }
        // Last check right before the write: the bytes on disk are still the ones we read.
        guard (try? Data(contentsOf: url, options: .uncached)) == original, !openElsewhere() else {
            throw DocumentFailure.changed
        }
        do { try data.write(to: url, options: .atomic) } catch { throw DocumentFailure.changed }
    }
}

/// What a person can name, and how its tables are found.
public enum DocumentFiles {
    public enum Kind: String, Sendable { case delimited, text, markdown, rtf, spreadsheet, word, pdf }

    public static func kind(of url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "csv", "tsv": return .delimited
        case "txt": return .text
        case "md", "markdown": return .markdown
        case "rtf": return .rtf
        case "xlsx": return .spreadsheet
        case "docx": return .word
        case "pdf": return .pdf
        default: return nil
        }
    }

    static func codec(for url: URL) -> (any DocumentCodec)? {
        switch kind(of: url) {
        case .delimited: return DelimitedCodec(tsv: url.pathExtension.lowercased() == "tsv", fileName: url.lastPathComponent)
        case .text: return TextCodec(style: .tabs, fileName: url.lastPathComponent)
        case .markdown: return TextCodec(style: .pipes, fileName: url.lastPathComponent)
        case .rtf: return RTFCodec(fileName: url.lastPathComponent)
        case .spreadsheet: return SpreadsheetCodec()
        case .word: return WordCodec()
        case .pdf, nil: return nil
        }
    }

    /// The tables in one named file, by name. A PDF has none of its own: see `PDFFields`.
    public static func tables(at url: URL, writable: Bool = true, slots: Int = 20) throws -> [FileTable] {
        let url = url.standardizedFileURL
        guard url.isFileURL, let codec = codec(for: url) else { throw DocumentFailure.unsupported }
        guard let data = try? Data(contentsOf: url, options: .uncached) else { throw DocumentFailure.changed }
        guard data.count <= FileTable.maxBytes else { throw DocumentFailure.unsupported }
        return try codec.tables(in: data).map {
            try FileTable(url: url, codec: codec, sheet: $0.sheet, table: $0.name, writable: writable, slots: slots)
        }
    }

    /// The source tables and the one destination the person named, paired with each source's ID column.
    /// `target` may end in `#name` to pick one sheet or table; otherwise the file must hold one table.
    /// PDFs among the sources become one table of their labelled fields, one row per file.
    public static func pairs(target: String, sources: [String]) throws -> [(source: any TableReader, table: FileTable, key: String)] {
        let (targetURL, targetName) = split(target)
        let candidates = try tables(at: targetURL).filter { targetName == nil || $0.table == targetName || $0.sheet == targetName }
        guard candidates.count == 1, let table = candidates.first, table.isWritable else { throw DocumentFailure.invalid }

        var readers: [any TableReader] = []
        var pdfs: [URL] = []
        for s in sources {
            let (url, name) = split(s)
            if kind(of: url) == .pdf { pdfs.append(url); continue }
            for t in try tables(at: url, writable: false)
            where (name == nil || t.table == name || t.sheet == name) && !(t.url == table.url && t.sheet == table.sheet && t.table == table.table) {
                readers.append(t)
            }
        }
        if !pdfs.isEmpty { readers.append(try PDFFields(files: pdfs)) }
        return readers.compactMap { reader in
            guard let state = try? reader.read(), !state.rows.isEmpty,
                  !state.rows.contains(where: { $0.allSatisfy(\.isEmpty) }),
                  let key = key(of: state) else { return nil }
            return (reader, table, key)
        }
    }

    static func split(_ spec: String) -> (URL, String?) {
        if let hash = spec.lastIndex(of: "#"), kind(of: URL(fileURLWithPath: String(spec[..<hash]))) != nil {
            return (URL(fileURLWithPath: String(spec[..<hash])), String(spec[spec.index(after: hash)...]))
        }
        return (URL(fileURLWithPath: spec), nil)
    }

    /// The leftmost column whose values are all filled and unique (ignoring case): the IDs.
    public static func key(of state: TableState) -> String? {
        state.headers.indices.first { column in
            let values = state.rows.map { $0[column] }
            let clean = values.allSatisfy { value in
                guard let first = value.first, let last = value.last else { return false }
                return !"=+-@".contains(first) && !first.isWhitespace && !last.isWhitespace
            }
            return clean && Set(values.map { $0.lowercased() }).count == values.count
        }.map { state.headers[$0] }
    }
}
