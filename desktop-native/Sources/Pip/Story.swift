import Foundation
import PipCore

/// What the window tells about one run: the four steps (Notice, Recall, Ask, Finish), one line of
/// headline, and the items with their marks. Built from data that exists and nothing else:
/// the engine's `TableRun` (the real table routine and `--demo-table`), or the made-up items of
/// `--demo-routine` / `--demo-numbers`. The views only draw it.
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
    /// Made-up items or tables. The window says so.
    var demo = false

    // MARK: What the window says

    private func items(_ mark: Mark) -> [Item] { items.filter { $0.mark == mark } }
    var verifiedCount: Int { items(.verified).count }
    var troubleCount: Int { items(.unverified).count + items(.failed).count }

    /// The stop Eti stands on: 0 Notice, 1 Recall, 2 Ask, 3 Finish.
    var step: Int { phase == .asking ? 2 : 3 }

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
        case .finished: return troubleCount > 0 ? .question : (stopped ? .leaving : .done)
        case .undone: return .hello
        }
    }

    var headline: String {
        switch phase {
        case .asking:
            return "Eti is waiting for your answer."
        case .working(let item):
            return items.count == 1 ? "Eti is \(words.going.lowercased()) the \(words.one)."
                                    : "Eti is \(words.going.lowercased()) \(words.one) \(item) of \(items.count)."
        case .undoing:
            return "Eti is taking it back."
        case .undone:
            return "Eti took \(words.count(items(.takenBack).count)) back."
        case .finished:
            let did = verifiedCount > 0 ? "Eti \(words.done) \(words.count(verifiedCount)) for you."
                                        : "Eti \(words.done) nothing."
            if troubleCount > 0 { return "\(did)\n\(troubleCount) \(troubleCount == 1 ? "needs" : "need") a look." }
            if stopped { return "\(did)\nYou stopped the rest." }
            return did
        }
    }

    /// One quiet line under the headline. Only what is true right now.
    var subtitle: String? {
        var parts: [String] = []
        if demo { parts.append(source == .demo ? "Demo. Nothing is written anywhere." : "Demo table, in memory only.") }
        if let note {
            parts.append(note)
        } else if phase == .finished, troubleCount == 0, !stopped, let elapsedMS {
            parts.append(String(format: "Done and checked in %.1f s.", Double(elapsedMS) / 1000))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The short line under each step.
    var stops: [String] {
        let ask = items.count == 1 ? "1 more?" : "Other \(items.count)?"
        let finish: String
        switch phase {
        case .asking: finish = ""
        case .working, .finished, .undoing: finish = "\(verifiedCount) of \(items.count)"
        case .undone: finish = "Taken back"
        }
        return [noticed, place, ask, finish]
    }

    struct Group: Equatable, Identifiable {
        var title: String
        var items: [Item]
        /// "Undo all" belongs to this group.
        var undo = false
        var id: String { title }
    }

    /// The rows, grouped. What needs a look comes first.
    var groups: [Group] {
        switch phase {
        case .asking, .working:
            return [Group(title: items.count == 1 ? "The last one" : "The other \(items.count)", items: items)]
        case .finished, .undoing, .undone:
            return [Group(title: "Couldn't verify", items: items(.unverified)),
                    Group(title: "Failed", items: items(.failed)),
                    Group(title: "Verified", items: items(.verified), undo: canUndo),
                    Group(title: "Taken back", items: items(.takenBack)),
                    Group(title: "Not \(words.done)", items: items(.pending))].filter { !$0.items.isEmpty }
        }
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
        stopped = run.phase == .stopped
        noticed = run.example
        place = spot.name
        app = "Numbers"
        document = spot.file
        line = face.text
        let headers = run.preview.headers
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
