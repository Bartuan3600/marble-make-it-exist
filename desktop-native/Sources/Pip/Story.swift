import Foundation
import PipCore

/// What the window's list tells about one run: a headline, what was checked, and the rows with
/// their marks. Built from data that exists and nothing else: the engine's `TableRun` (the real
/// table routine and `--demo-table`), a saved `TableRecord` from an earlier run, or the made-up
/// items of `--demo-routine` / `--demo-numbers`. The views only draw it.
struct RunStory: Equatable {
    enum Source: Equatable { case table, demo }

    enum Phase: Equatable {
        /// The offer is on the pill. Nothing is written.
        case asking
        case working(item: Int)
        /// Done, failed or stopped.
        case finished
        case undoing
        case undone
    }

    /// A shape, not a colour: empty, a tick, a question mark, a cross.
    enum Mark: Equatable {
        case pending
        /// Written, read back and equal to what was proposed.
        case verified
        /// Written or tried, but the read-back did not confirm it. The row needs a look.
        case unverified
        case failed
        /// Verified first, then removed again by Undo.
        case takenBack
    }

    struct Item: Equatable, Identifiable {
        var id: String
        /// The item's key, drawn bold: "INV-205". May be empty.
        var key: String
        /// The rest of its name: "Larkspur Tea".
        var name: String
        /// Cells and the other values, shown when the pointer is on the row: "A6:D6 · €1,240.00".
        var detail: String
        /// The value shown at the end of the row: the amount, or the last column.
        var value = ""
        /// Every value with its column, one per line, for the tooltip and VoiceOver.
        var fields: String
        var mark: Mark
    }

    /// The words of this kind of run: "row", "rows", "Filling", "filled".
    struct Words: Equatable {
        var one = "row"
        var many = "rows"
        var going = "Filling"
        var done = "filled"
        /// "added to Invoice Log", "filled in Payables".
        var into = "in"

        static let table = Words(going: "Adding", done: "added", into: "to")

        func count(_ number: Int) -> String { number == 1 ? "1 \(one)" : "\(number) \(many)" }
    }

    struct Key: Equatable {
        var label: String
        var meaning: String
    }

    var source: Source
    var phase: Phase
    /// The person stopped the run.
    var stopped = false
    /// Notice: what the person did by hand, e.g. the key of the row they typed.
    var noticed: String
    /// Recall: the place Eti found, e.g. the table's name.
    var place: String
    var app: String
    /// The document on disk, if there is one to open.
    var document: URL?
    /// The pill's own line right now ("Same for the other 3?", "Row 2 of 3").
    var line: String
    var items: [Item]
    var words = Words()
    /// The keys that work right now, as the pill holds them.
    var keys: [Key] = []
    /// The engine can take the verified items back.
    var canUndo = false
    var elapsedMS: Int?
    /// One closing line from an Undo ("A row was changed, so I left them.").
    var note: String?
    /// What the person's own rule kept out ("INV-206 left for you: over €1,000.").
    var leftOut: String?
    /// From a saved record of an earlier run: there is no Undo any more.
    var saved = false
    /// Made-up items or tables. The window says so.
    var demo = false

    // MARK: What the window says

    private func items(_ mark: Mark) -> [Item] { items.filter { $0.mark == mark } }
    var verifiedCount: Int { items(.verified).count }
    var troubleCount: Int { items(.unverified).count + items(.failed).count }

    var isLive: Bool {
        switch phase {
        case .asking, .working, .undoing: return true
        case .finished, .undone: return false
        }
    }

    var dog: DogState {
        switch phase {
        case .asking: return .question
        case .working, .undoing: return .working
        case .finished: return needsLook ? .question : (stopped ? .leaving : .done)
        case .undone: return .hello
        }
    }

    /// The person has to look at the table: a row was written or tried, and not confirmed.
    var needsLook: Bool { phase == .finished && (troubleCount > 0 || interrupted) }
    /// Etc. quit in the middle of this run.
    var interrupted = false

    /// Marks tell rows apart. While nothing is written, or all of it is gone again, there is nothing to tell.
    var showsMarks: Bool { phase != .asking && phase != .undone }

    private func placed(_ text: String) -> String { place.isEmpty ? text : "\(text) \(words.into) \(place)" }

    var headline: String {
        switch phase {
        case .asking:
            return line
        case .working(let item):
            return placed("\(words.going) \(words.one) \(item) of \(items.count)")
        case .undoing:
            return "Taking it back"
        case .undone:
            return "\(words.count(items(.takenBack).count)) taken back"
        case .finished:
            if interrupted { return "Stopped in the middle" }
            let did = "\(words.count(verifiedCount)) \(words.done)"
            if troubleCount > 0 {
                let look = "\(troubleCount) \(troubleCount == 1 ? "needs" : "need") your look"
                return verifiedCount > 0 ? "\(did), \(look)" : "\(words.count(troubleCount)) \(troubleCount == 1 ? "needs" : "need") your look"
            }
            if verifiedCount == 0 { return "Stopped. No \(words.many) were \(words.done)." }
            return placed(did)
        }
    }

    /// Quiet lines under the headline. Only what is true right now.
    var lines: [String] {
        var parts: [String] = []
        if demo { parts.append(source == .demo ? "Demo. Nothing is written anywhere." : "Demo table, in memory only.") }
        let open = items(.pending).count
        switch phase {
        case .asking:
            parts.append("Nothing is written until you say yes.")
        case .finished where interrupted:
            parts.append("Etc. closed while it was writing. Look at \(place).")
        case .finished where troubleCount > 0:
            let rows = (items(.unverified) + items(.failed)).map { [$0.key, $0.name].filter { !$0.isEmpty }.joined(separator: " ") }
            parts.append("Eti couldn’t confirm \(rows.joined(separator: ", ")).")
        case .finished where verifiedCount > 0 && source != .demo:   // made-up items: nothing was read back
            parts.append(verifiedCount == 1 ? "Read back and checked." : "Every \(words.one) was read back and checked.")
        default:
            break
        }
        if phase == .finished, !interrupted, open > 0 {
            parts.append(open == items.count ? "\(words.count(open)) still yours to do."
                                             : "\(words.count(open)) not reached, still yours to do.")
        }
        if let leftOut { parts.append(leftOut) }
        if let note { parts.append(note) }
        return parts
    }

    /// The IDs on one line, for a run whose rows are folded away.
    var keysLine: String {
        items.map { $0.key.isEmpty ? $0.name : $0.key }.joined(separator: ", ")
    }

    /// One line instead of the rows: the IDs and how they ended, then what still matters.
    var foldedLines: [String] {
        let allChecked = phase == .finished && verifiedCount == items.count
        var parts = [keysLine + (allChecked ? (source == .demo ? " · sample" : " · all checked") : "")]
        if !allChecked { return parts + lines }
        if demo { parts[0] += " · demo" }
        return parts + [leftOut, note].compactMap { $0 }
    }

    /// The column a person looks at first: the amount, else the last one.
    static func valueColumn(_ headers: [String]) -> Int? {
        let names = ["amount", "total", "price", "cost", "sum", "betrag"]
        return headers.lastIndex { names.contains($0.lowercased()) } ?? headers.indices.last
    }
}

// MARK: From the engine's table run

extension RunStory {
    /// `undoing`: Undo is at work right now. `undone`: Undo removed the verified rows.
    init(table run: TableRun, undoing: Bool, undone: Bool, note: String?, demo: Bool) {
        let spot = TableSpot(run.preview.destination)
        let face = run.face
        let ended: Bool
        switch run.phase {
        case .review:
            phase = .asking
            ended = false
        case .working(let item):
            phase = .working(item: item)
            ended = false
        case .done, .failed, .stopped, .dismissed:
            phase = undone ? .undone : (undoing ? .undoing : .finished)
            ended = true
        }
        source = .table
        words = .table
        leftOut = ended ? (run.skippedSummary ?? run.preview.leftOutLine) : run.preview.leftOutLine
        stopped = run.phase == .stopped
        noticed = run.example
        place = spot.name
        app = spot.app
        document = spot.file
        line = face.text
        let headers = run.preview.headers
        let column = Self.valueColumn(headers)
        items = run.preview.rows.map { row in
            let first = row.firstValue
            var rest = row.values.filter { !$0.isEmpty && $0 != row.caseID }
            if let first, let index = rest.firstIndex(of: first) { rest.remove(at: index) }
            let fields = zip(headers, row.values).map { "\($0): \($1)" }
            let mark: Mark
            switch row.state {
            case .pending: mark = .pending
            case .written: mark = ended ? .unverified : .pending
            // The engine's "failed" covers a write that could not be read back as proposed.
            case .failed: mark = .unverified
            case .verified: mark = undone ? .takenBack : .verified
            }
            return Item(id: row.id, key: row.caseID, name: first ?? "",
                        detail: ([row.range] + rest).joined(separator: " · "),
                        value: Self.value(row.values, column, not: [row.caseID, first ?? ""]),
                        fields: (fields + ["Cells: \(row.range)"]).joined(separator: "\n"), mark: mark)
        }
        switch face.accessory {
        case .key:
            keys = [Key(label: PillKey.yes.label, meaning: "yes"), Key(label: PillKey.waveOff.label, meaning: "no")]
        case .progress where face.canStop:
            keys = [Key(label: PillKey.waveOff.label, meaning: "stop")]
        case .none where run.phase == .review:
            keys = [Key(label: PillKey.waveOff.label, meaning: "no")]
        default:
            keys = []
        }
        canUndo = phase == .finished && run.preview.verifiedCount > 0
        elapsedMS = run.preview.elapsedMS
        self.note = note
        self.demo = demo
    }
}

// MARK: From a saved run

extension RunStory {
    private static func value(_ values: [String], _ column: Int?, not shown: [String]) -> String {
        guard let column, values.indices.contains(column), !shown.contains(values[column]) else { return "" }
        return values[column]
    }

    init(record: TableRecord) {
        source = .table
        words = .table
        saved = true
        phase = record.outcome == .undone ? .undone : .finished
        interrupted = record.outcome == .working
        stopped = record.outcome == .stopped
        noticed = record.example
        place = record.table
        document = record.document.hasPrefix("/") ? URL(fileURLWithPath: record.document) : nil
        app = TableSpot.app(for: document)
        line = ""
        leftOut = record.skippedSummary ?? record.leftOutLine
        let headers = record.columns.map(\.destination)
        let column = Self.valueColumn(headers)
        items = record.rows.map { row in
            let first = row.values.first { !$0.isEmpty && $0 != row.caseID } ?? ""
            let mark: Mark
            switch row.state {
            case .pending: mark = .pending
            case .unverified: mark = .unverified
            case .verified: mark = record.outcome == .undone ? .takenBack : .verified
            }
            return Item(id: row.range, key: row.caseID, name: first, detail: row.range,
                        value: Self.value(row.values, column, not: [row.caseID, first]),
                        fields: (zip(headers, row.values).map { "\($0): \($1)" } + ["Cells: \(row.range)"]).joined(separator: "\n"),
                        mark: mark)
        }
    }
}

// MARK: From the routine demo (made-up items)

extension RunStory {
    /// nil: this look has no items to tell about (the demo is over, or it is its closing note).
    init?(demo look: PillLook, kind: RoutineDemo.Kind, stage: RoutineDemo.Stage) {
        guard let routine = look.routine else { return nil }
        let ended: Bool
        switch stage {
        case .off, .undone:
            return nil
        case .offer:
            phase = .asking
            ended = false
        case .working(let item):
            phase = .working(item: item)
            ended = false
        case .done, .failed, .unverified, .stopped:
            phase = .finished
            ended = true
        case .undoing:
            phase = .undoing
            ended = true
        }
        source = .demo
        if case .stopped = stage { stopped = true }
        noticed = routine.learnedFrom.last ?? ""
        place = routine.destination.components(separatedBy: " · ").last ?? routine.destination
        app = kind.app
        line = look.text
        items = routine.items.map { item in
            let keyed = item.label.hasPrefix(item.id + " ")
            let mark: Mark
            switch item.state {
            case .pending: mark = .pending
            case .written: mark = ended ? .unverified : .pending
            case .failed: mark = .failed
            case .verified: mark = .verified
            }
            return Item(id: item.id, key: keyed ? item.id : "",
                        name: keyed ? String(item.label.dropFirst(item.id.count + 1)) : item.label,
                        detail: item.detail, fields: item.detail, mark: mark)
        }
        words = Words(one: kind.noun.one, many: kind.noun.many, going: kind.verb.going, done: kind.verb.done)
        switch look.accessory {
        case .key:
            keys = [Key(label: PillKey.yes.label, meaning: "yes"), Key(label: PillKey.waveOff.label, meaning: "no")]
        case .progress(_, _, let stop) where stop:
            keys = [Key(label: PillKey.waveOff.label, meaning: "stop")]
        default:
            keys = []
        }
        canUndo = phase == .finished && look.accessory == .undo
        elapsedMS = routine.elapsedMS
        demo = true
    }

    /// The demo's Undo is over: everything it had made is gone again.
    mutating func demoUndone() {
        phase = .undone
        canUndo = false
        keys = []
        for index in items.indices where items[index].mark == .verified || items[index].mark == .unverified {
            items[index].mark = .takenBack
        }
    }

    /// The pill left. What was only an offer is over; a result stays, without the pill's Undo.
    mutating func demoLeft() {
        canUndo = false
        keys = []
    }
}
