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
    struct Spec: Equatable, Codable {
        let target: String
        let sources: [String]

        /// "Payment log.xlsx · Log" for the menu.
        var name: String {
            let (url, table) = DocumentFiles.split(target)
            return table.map { url.lastPathComponent + " · " + $0 } ?? url.lastPathComponent
        }
    }

    private static let savedKey = "documentFiles"

    /// The files chosen with "Use files…", kept until the person stops using them. Paths only, no content.
    static var saved: Spec? {
        get { UserDefaults.standard.data(forKey: savedKey).flatMap { try? JSONDecoder().decode(Spec.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: savedKey) }
            else { UserDefaults.standard.removeObject(forKey: savedKey) }
        }
    }

    /// Launch flags win over the saved choice.
    static func current(_ arguments: [String]) -> Spec? { spec(arguments) ?? saved }

    static func spec(_ arguments: [String]) -> Spec? {
        func values(_ flag: String) -> [String] {
            arguments.filter { $0.hasPrefix(flag + "=") }.map { String($0.dropFirst(flag.count + 1)) }.filter { !$0.isEmpty }
        }
        guard let target = values("--document-target").first else { return nil }
        let sources = values("--document-source")
        return Spec(target: target, sources: sources.isEmpty ? [target] : sources)
    }

    static func make(arguments: [String]) -> TableSource? { current(arguments).map(make) }

    static func make(_ spec: Spec) -> TableSource {
        let path = DocumentFiles.split(spec.target).0.path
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
            },
            open: { _ in
                let (url, name) = DocumentFiles.split(spec.target)
                let all = ((try? DocumentFiles.tables(at: url)) ?? []).filter { $0.isWritable && !$0.completesRows }
                return all.filter { name == nil || $0.table == name || $0.sheet == name }.compactMap { table in
                    guard let state = try? table.read(), state.rows.last?.allSatisfy(\.isEmpty) == true else { return nil }
                    // A file is named by its file, not by a table inside it.
                    return OpenTable(table: table, name: url.deletingPathExtension().lastPathComponent, headers: state.headers,
                                     bundleID: "file")
                }
            })
    }
}

// MARK: Choosing files

import AppKit
import UniformTypeIdentifiers

extension DocumentSource {
    static let fillable = ["xlsx", "docx", "csv", "tsv", "txt", "md", "rtf"]
    static let readable = fillable + ["pdf"]

    /// Two open panels: the one file to fill, then the files to copy from. A file with several tables,
    /// lists or forms asks which one. nil: the person cancelled, or the file has nothing Etc. can fill.
    @MainActor
    static func choose() -> Spec? {
        NSApp.activate()
        let fill = NSOpenPanel()
        fill.message = "Choose the file Etc. may fill. Nothing is written without your yes."
        fill.prompt = "Fill This File"
        fill.allowedContentTypes = fillable.compactMap { UTType(filenameExtension: $0) }
        fill.allowsMultipleSelection = false
        guard fill.runModal() == .OK, let target = fill.url else { return nil }

        let tables = ((try? DocumentFiles.tables(at: target)) ?? []).filter(\.isWritable)
        guard !tables.isEmpty else {
            alert("Etc. found no table, list or form in \(target.lastPathComponent).",
                  "A table needs a header row; a list needs items like \"- INV-101 · Birch & Co\"; a form needs lines like \"Customer: ____\".")
            return nil
        }
        var spec = target.path
        if tables.count > 1 {
            let names = tables.map(\.table)
            guard let picked = pick(names, in: target.lastPathComponent) else { return nil }
            spec += "#" + picked
        }

        let from = NSOpenPanel()
        from.message = "Choose the files to copy from. PDFs give their \"Label: value\" lines."
        from.prompt = "Copy From These"
        from.allowedContentTypes = readable.compactMap { UTType(filenameExtension: $0) }
        from.allowsMultipleSelection = true
        guard from.runModal() == .OK, !from.urls.isEmpty else { return nil }
        let chosen = Spec(target: spec, sources: from.urls.map(\.path))
        guard let pairs = try? DocumentFiles.pairs(target: chosen.target, sources: chosen.sources), !pairs.isEmpty else {
            alert("Etc. found nothing to copy from.", "A source needs a column whose values are all filled and different, such as invoice numbers.")
            return nil
        }
        return chosen
    }

    @MainActor
    private static func pick(_ names: [String], in file: String) -> String? {
        let a = NSAlert()
        a.messageText = "\(file) has \(names.count) places Etc. could fill. Which one?"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
        popup.addItems(withTitles: names)
        a.accessoryView = popup
        a.addButton(withTitle: "Use This")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn ? popup.titleOfSelectedItem : nil
    }

    @MainActor
    private static func alert(_ title: String, _ detail: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.runModal()
    }
}
