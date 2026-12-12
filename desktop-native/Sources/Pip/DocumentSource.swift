import Foundation
import PipCore

/// Saved files the person names at launch, instead of the front Numbers document (#150):
///
///     --document-target=/path/Payment log.xlsx#Log     the one table to fill (`#sheet` when the file has several)
///     --document-source=/path/Invoices.csv             a table to copy from (repeat the flag for more files)
///     --document-source=/path/INV-201.pdf              PDFs become one table of their "Label: value" fields
///
/// Formats: .xlsx, .docx, .csv, .tsv, .txt (tab-separated), .md (pipe tables) and .rtf; PDF only as a source.
/// The engine is the same as for Numbers: it offers rows only after the person adds one example row and
/// saves, writes only after a yes, reads every row back and can Undo. A file that is open in Office or
/// LibreOffice is never written (the write is refused and the offer stays).
enum DocumentSource {
    struct Spec: Equatable {
        let target: String
        let sources: [String]
    }

    static func spec(_ arguments: [String]) -> Spec? {
        func values(_ flag: String) -> [String] {
            arguments.filter { $0.hasPrefix(flag + "=") }.map { String($0.dropFirst(flag.count + 1)) }.filter { !$0.isEmpty }
        }
        guard let target = values("--document-target").first else { return nil }
        let sources = values("--document-source")
        return Spec(target: target, sources: sources.isEmpty ? [target] : sources)
    }

    static func make(arguments: [String]) -> TableSource? {
        guard let spec = spec(arguments) else { return nil }
        let path = String(spec.target.split(separator: "#", maxSplits: 1).first ?? "")
        // A stable place: the watcher picks the pairs once and then only forwards changes to the engine.
        // It changes only when the destination file appears or disappears.
        let place = TablePlace(path: path, sheet: "files", tables: spec.sources)
        return TableSource(
            isActive: { true },
            locate: { FileManager.default.fileExists(atPath: path) ? place : nil },
            pairs: { _ in
                do {
                    let pairs = try DocumentFiles.pairs(target: spec.target, sources: spec.sources)
                    if pairs.isEmpty { Log.write("documents: no source table with a unique ID column") }
                    return pairs.map { TablePair(source: $0.source, table: $0.table, key: $0.key) }
                } catch {
                    Log.write("documents: could not use the named files (\(error))")
                    return []
                }
            })
    }
}
