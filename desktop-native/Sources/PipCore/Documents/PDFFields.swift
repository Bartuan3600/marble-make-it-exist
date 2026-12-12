import Foundation
import PDFKit

/// Read-only source: labelled fields ("Invoice: INV-118") from explicitly named PDFs, one row per file.
/// Columns are the labels every file has, in the order of the first file. Nothing is ever written to a PDF.
public struct PDFFields: TableReader {
    public let files: [URL]

    static let maxFiles = 200
    static let maxPages = 20

    public init(files: [URL]) throws {
        let files = files.map(\.standardizedFileURL)
        guard !files.isEmpty, files.count <= Self.maxFiles, Set(files).count == files.count,
              files.allSatisfy({ $0.isFileURL && $0.pathExtension.lowercased() == "pdf" }) else { throw DocumentFailure.invalid }
        self.files = files
    }

    /// "Label: value" pairs of one text, first occurrence of each label wins.
    static func fields(in text: String) -> [(label: String, value: String)] {
        var out: [(String, String)] = []
        var seen = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let label = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard (1...40).contains(label.count), !value.isEmpty, value.count <= 256,
                  label.first?.isLetter == true,
                  label.allSatisfy({ $0.isLetter || $0.isNumber || " #.-/()".contains($0) }),
                  seen.insert(label.lowercased()).inserted else { continue }
            out.append((label, value))
        }
        return out
    }

    static func text(of url: URL) throws -> String {
        guard let doc = PDFDocument(url: url), !doc.isEncrypted || doc.isLocked == false,
              doc.pageCount <= maxPages else { throw DocumentFailure.unsupported }
        return (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
    }

    public func read() throws -> TableState {
        let records = try files.map { Self.fields(in: try Self.text(of: $0)) }
        guard let first = records.first else { throw DocumentFailure.changed }
        let headers = first.map(\.label).filter { label in
            records.allSatisfy { r in r.contains { $0.label.lowercased() == label.lowercased() } }
        }
        guard (2...26).contains(headers.count) else { throw DocumentFailure.unsupported }
        let rows = records.map { r in
            headers.map { h in r.first { $0.label.lowercased() == h.lowercased() }!.value }
        }
        let folder = files[0].deletingLastPathComponent().path
        let names = files.map(\.lastPathComponent).joined(separator: ", ")
        let table = names.count <= 200 ? names : "\(files.count) PDF files"
        return TableState(documentID: folder, sheet: "PDF", table: table, headers: headers, rows: rows)
    }
}
