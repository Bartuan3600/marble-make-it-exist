import Foundation
import PipCore

/// A table that is open and can be filled, as the watcher read it once.
struct OpenTable: Sendable {
    let table: any TableWriter
    let name: String
    let headers: [String]
    let bundleID: String
}

/// Work Eti knows, for one document folder and one open table: the engine's batch and why it was recognised.
@MainActor
final class KnownWork {
    struct Current {
        let match: ProcessMatch
        let batch: TableBatch
        let documents: SteadyDocuments
        /// The person told Eti to do this: a change to make to the offer first. nil: none.
        var change: String?
        var wasTold = false
    }
    /// The same work is offered once: the batch keeps a no, a Stop and an Undo. New files make it new work.
    private struct Key: Hashable {
        let process: String
        let table: String
        let files: [URL]
    }

    private let trail: ActivityTrail
    private let limit: @Sendable () -> AmountLimit?
    private let names: @Sendable () -> [String]
    private var tables: [OpenTable] = []
    private var batches: [Key: Current] = [:]
    private var told: String?
    /// What the person told Eti to do. It is offered also when Eti offered it before and got a no.
    private(set) var wanted: SpokenWork?

    init(trail: ActivityTrail, limit: @escaping @Sendable () -> AmountLimit?, names: @escaping @Sendable () -> [String]) {
        self.trail = trail
        self.limit = limit
        self.names = names
    }

    func open(_ tables: [OpenTable]) { self.tables = tables }

    func want(_ work: SpokenWork?) { wanted = work }

    /// A table for this work is open.
    func hasTable(for process: KnownProcess) -> Bool { tables.contains { process.columns(for: $0.headers) != nil } }

    func forget() {
        tables = []
        batches = [:]
        told = nil
        wanted = nil
    }

    /// What the last minute looks like, with the open tables. nil: unknown work, or nothing Eti can finish here.
    func recognise() async -> Current? {
        for table in tables { trail.noticeTable(name: table.name, headers: table.headers, bundleID: table.bundleID) }
        let signals = trail.log.recent()
        let wanted = wanted
        let seen = await Task.detached {
            wanted.map { ProcessMatcher.recognise(signals, for: $0, now: Date()) } ?? ProcessMatcher.recognise(signals, now: Date())
        }.value
        tell(seen)
        guard case .known(let match) = seen, match.process.canFinish, let document = match.document,
              let columns = match.columns, let key = match.process.key,
              let target = tables.first(where: { $0.headers == columns.map(\.destination) }) else { return nil }
        let process = match.process
        let files = await Task.detached { ActivityLog.siblings(of: document) }.value
        guard let state = try? target.table.read() else { return nil }
        let id = Key(process: process.id, table: [state.documentID, state.sheet, state.table].joined(separator: "\n"), files: files)
        if wanted == nil, let same = batches[id] { return Current(match: match, batch: same.batch, documents: same.documents) }
        guard let documents = SteadyDocuments(process: process, files: files) else { return nil }
        let batch = TableBatch(table: target.table, source: documents, key: key.name, mapping: columns, limit: limit, names: names)
        var new = Current(match: match, batch: batch, documents: documents)
        batches[id] = new
        KnownTables.remember(state.documentID, for: process)
        if let wanted {
            new.wasTold = true
            new.change = await Task.detached { wanted.change(for: documents.reading().rows.map(\.values)) }.value
        }
        return new
    }

    /// The log says which kind of work it was, never what is in it.
    private func tell(_ seen: Recognition) {
        let now: String
        switch seen {
        case .nothing: now = "nothing known"
        case .unsure(let all): now = "unsure between \(all.map(\.id).joined(separator: ", "))"
        case .known(let match): now = match.process.id + (match.columns == nil ? ", no table for it" : "")
        }
        guard now != told else { return }
        told = now
        Log.write("recognition: \(now)")
    }
}

/// `ProcessDocuments`, read again only when a file changed: the engine asks before every row.
final class SteadyDocuments: TableReader, @unchecked Sendable {
    private let documents: ProcessDocuments
    private let lock = NSLock()
    private var versions: [OpenedPDF.Version?]?
    private var last: ProcessDocuments.Reading?

    init?(process: KnownProcess, files: [URL]) {
        guard let documents = try? ProcessDocuments(process: process, files: files) else { return nil }
        self.documents = documents
    }

    func reading() -> ProcessDocuments.Reading {
        lock.withLock {
            let now = documents.files.map { OpenedPDF.Version(of: $0) }
            if let last, versions == now { return last }
            let fresh = documents.reading()
            versions = now
            last = fresh
            return fresh
        }
    }

    func read() throws -> TableState { try documents.state(of: reading()) }

    /// Files of this kind that Eti could not use, with the reason. Other kinds of documents are not worth a word.
    var leftOut: [String] {
        reading().skipped.filter { $0.reason != ProcessDocuments.otherKind }
            .map { "Not read: \($0.file.lastPathComponent), \($0.reason)" }
    }
}

extension PlanLook {
    /// The plan before the yes.
    init(_ work: KnownWork.Current, rows: Int, table: String) {
        let count = work.documents.reading().rows.count
        self.init(process: work.match.process, reasons: work.match.reasons + work.documents.leftOut.prefix(1))
        set(.readDocuments, .pending, detail: "\(count) PDF\(count == 1 ? "" : "s")")
        set(.fillTable, .pending, detail: rows == 1 ? "1 row" : "\(rows) rows")
    }
}
