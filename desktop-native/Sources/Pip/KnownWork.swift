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

    private let savedRoutines: SavedRoutineBook?
    /// Work learned from rows the person typed from a document.
    private let habits: HabitBook
    /// The tables as they were at the last look, to notice the one row the person finishes.
    private var looked: [String: TableState] = [:]
    private let trail: ActivityTrail
    private let limit: @Sendable () -> AmountLimit?
    private let names: @Sendable () -> [String]
    private var tables: [OpenTable] = []
    private var batches: [Key: Current] = [:]
    private var told: String?
    /// What the person told Eti to do. It is offered also when Eti offered it before and got a no.
    private(set) var wanted: SpokenWork?
    private var nudges = NudgeBook()
    private var nudge: Nudge?
    /// The last look without a table in front, so that a PDF is not matched again every second.
    private var glanced: (what: [ActivitySignal.What], seen: Recognition)?

    init(trail: ActivityTrail, habits: HabitBook = HabitBook(url: nil), limit: @escaping @Sendable () -> AmountLimit?, names: @escaping @Sendable () -> [String],
         savedRoutines: SavedRoutineBook? = nil) {
        self.savedRoutines = savedRoutines
        self.trail = trail
        self.habits = habits
        self.limit = limit
        self.names = names
    }

    func open(_ tables: [OpenTable]) { self.tables = tables }

    func want(_ work: SpokenWork?) { wanted = work }

    /// A table for this work is open.
    func hasTable(for process: KnownProcess) -> Bool { tables.contains { process.columns(for: $0.headers) != nil } }

    func forget() {
        tables = []
        looked = [:]
        batches = [:]
        told = nil
        wanted = nil
        nudge = nil       // what was said stays said
        glanced = nil
    }

    /// One quiet line about what Eti noticed and cannot do, once. nil: nothing to say, or not now.
    /// Call it once for every look. `free`: nothing is on the pill and the person is not typing.
    func line(free: Bool) -> Nudge? { nudges.next(nudge, free: free) }

    /// The table app is not in front: only the open document is looked at, and there is nothing to offer.
    func glance() async {
        let now = Date()
        let signals = trail.log.recent().filter { if case .window = $0.what { false } else { true } }
        guard let document = Nudge.document(in: signals), now.timeIntervalSince(document.at) < 5 else {
            nudge = nil
            return
        }
        let what = signals.map(\.what)
        let seen: Recognition
        if let glanced, glanced.what == what {
            seen = glanced.seen
        } else {
            let habits = habits
            seen = await Task.detached { habits.look(signals, tables: [], now: now) }.value
            glanced = (what, seen)
            tell(seen)
        }
        nudge = Nudge(seen, in: signals, tables: [])
    }

    /// What the last minute looks like, with the open tables. nil: unknown work, or nothing Eti can finish here.
    func recognise() async -> Current? {
        for table in tables { trail.noticeTable(name: table.name, headers: table.headers, bundleID: table.bundleID) }
        let signals = trail.log.recent()
        let wanted = wanted
        let habits = habits, open = tables.map(\.headers)
        let seen = await Task.detached { habits.look(signals, tables: open, told: wanted) }.value
        tell(seen)
        nudge = Nudge(seen, in: signals, tables: tables.map { ($0.name, $0.headers) })
        guard case .known(let match) = seen, match.process.canFinish, let document = match.document,
              let columns = match.columns, let key = match.process.key,
              let target = tables.first(where: { $0.headers == columns.map(\.destination) }) else { return nil }
        let process = match.process
        let files = await Task.detached { ActivityLog.siblings(of: document) }.value
        guard let state = try? target.table.read() else { return nil }
        let id = Key(process: process.id, table: [state.documentID, state.sheet, state.table].joined(separator: "\n"), files: files)
        if wanted == nil, let same = batches[id] { return Current(match: match, batch: same.batch, documents: same.documents) }
        guard let documents = SteadyDocuments(process: process, files: files) else { return nil }
        let batch = TableBatch(table: target.table, source: documents, key: key.name, mapping: columns,
                               savedRoutines: NumbersApp.ids.contains(target.bundleID) ? savedRoutines : nil,
                               limit: limit, names: names)
        var new = Current(match: match, batch: batch, documents: documents)
        batches[id] = new
        KnownTables.remember(state.documentID, for: process)
        if let wanted {
            new.wasTold = true
            new.change = await Task.detached { wanted.change(for: documents.reading().rows.map(\.values)) }.value
        }
        return new
    }

    /// The person may have finished a row from an open document. Then Eti learns where its values stand.
    /// The tables are only read while a document was open in the last minute and a half.
    func learn() async -> HabitBook.Lesson {
        let documents = trail.log.recent().compactMap { signal -> (file: URL, text: String)? in
            if case .document(let file, let text) = signal.what { (file, text) } else { nil }
        }
        guard !documents.isEmpty, habits.isOn else { looked = [:]; return .nothing }
        for table in tables.prefix(3) {
            let before = looked[table.name], habits = habits
            let (state, lesson) = await Task.detached { () -> (TableState?, HabitBook.Lesson) in
                guard let state = try? table.table.read() else { return (nil, .nothing) }
                guard let before, let row = HabitBook.finished(before, state) else { return (state, .nothing) }
                return (state, habits.learn(row: row, of: state, from: documents))
            }.value
            guard !Task.isCancelled else { return .nothing }
            looked[table.name] = state
            if lesson != .nothing { return lesson }
        }
        return .nothing
    }

    /// Eti wrote or removed rows itself. They teach nothing: the next look starts from what is there then.
    func lookAfresh() { looked = [:] }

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
    init(_ work: KnownWork.Current, review: TablePreview) {
        let rows = review.rows.count
        let count = work.documents.reading().rows.count
        self.init(process: work.match.process, reasons: work.match.reasons + work.documents.leftOut.prefix(1))
        // The files were read on this Mac to make the offer. The yes is for the steps after that.
        set(.readDocuments, .done, detail: "\(count) PDF\(count == 1 ? "" : "s"), already read")
        set(.fillTable, .pending, detail: rows == 1 ? "1 row" : "\(rows) rows")
        leftOut = review.leftOutLine
    }
}
