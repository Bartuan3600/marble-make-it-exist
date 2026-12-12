import PipCore
import SwiftUI

/// What the pill view draws: PipCore's `PillFace`, plus the routine card, the Stop control and the mic.
///
/// `init(_ face:)` maps PipCore's `PillFace` and its read-only `RoutineFace` (`face.routine`).
/// `RoutineLook` is the view's copy of that routine, because the demos (RoutineDemo.swift) build
/// and change their made-up items, which PipCore's read-only face does not allow. Its item states
/// are PipCore's own (`TablePreview.Row.State`).
/// PREVIEW: `VoiceFace` is still a local shape; only the demo flags fill it.
struct PillLook: Equatable {
    enum Accessory: Equatable {
        case none
        /// The yes-key chip. `yes: true` adds the word "yes" (a question).
        case key(yes: Bool)
        /// `step` of `of` are finished. `stop`: the person can stop the run from the pill.
        case progress(step: Int, of: Int, stop: Bool)
        case undo
        /// Only the ×: something Eti noticed and cannot do. There is nothing to say yes to.
        case dismiss
    }

    var text: String
    var accessory: Accessory
    var dog: DogState
    var demo: Bool
    var why: WhyLook?
    /// A click on the pill means yes.
    var clickAccepts: Bool
    var routine: RoutineLook?
    /// A click on a row of the card takes it out of the offer.
    var canDropRows = false
    /// The microphone and what was heard. nil: this pill has nothing to do with voice.
    var voice: VoiceFace?
    /// Teach Eti is recording: the pill shows the apps in use and a Done chip (TeachEtiViews.swift).
    var teach: TeachPillLook? = nil
    /// How sure Eti is that a learned routine fits, and how it would run it. Drawn on the routine card.
    var confidence: BlueprintConfidence? = nil
    /// The look at the result after a run: checking, fixing with mouse and keys, checked.
    var review: CompletionReviewState? = nil
    /// A known process: who does what. The same list is the offer, the progress and the receipt.
    /// With a plan the card is always there, and `routine`'s rows stand inside its fill step.
    var plan: PlanLook?
    /// Teach Eti: the click-to-talk mic for spoken improvements. nil: no such mic on this pill.
    var teachVoice: TeachVoiceLook? = nil
    /// Teach Eti: spoken improvements saved for this routine, as note chips on the card.
    var refinements: [String] = []
    var fromRoutine: String?
    var saveRoutineName: String?
    var pendingRule: String?
    var confirmRuleAndRun = false
    var routineNotice: String?
    var skippedSummary: String?
    /// A result is on the pill (done, stopped, failed): it shows a quiet × that sends it away.
    /// Undo stays in the window. Not while "Save as a routine?" is up: its card has its own no.
    var dismissable = false
    var canDismiss: Bool { dismissable && saveRoutineName == nil }

    init(text: String, accessory: Accessory, dog: DogState, demo: Bool, why: WhyLook? = nil,
         clickAccepts: Bool = false, routine: RoutineLook? = nil, voice: VoiceFace? = nil, plan: PlanLook? = nil) {
        self.text = text
        self.accessory = accessory
        self.dog = dog
        self.demo = demo
        self.why = why
        self.clickAccepts = clickAccepts
        self.routine = routine
        self.voice = voice
        self.plan = plan
    }

    init(_ face: PillFace) {
        switch face.accessory {
        case .none: accessory = .none
        case .key(let yes): accessory = .key(yes: yes)
        case .progress(let step, let of): accessory = .progress(step: step, of: of, stop: face.canStop)
        case .undo: accessory = .undo
        }
        text = face.text
        // While rows are written the pill says only how far it is, in Eti's word for it. The rows
        // themselves are on the card, under the pointer.
        if case .progress = face.accessory, text.hasPrefix("Row ") { text = "Filling " + text.dropFirst(4) }
        dog = DogState(face.mood)
        demo = face.demo
        let routine = face.routine.map(RoutineLook.init)
        why = face.why.map { card in
            // The engine names the destination with the document's full path. Show the short place only.
            let what = face.routine.map { card.what.replacingOccurrences(of: $0.destination,
                                                                          with: TableSpot($0.destination).short) }
            return WhyLook(what: what ?? card.what, reason: card.reason, source: card.source)
        }
        clickAccepts = face.clickAccepts
        self.routine = routine
        voice = nil     // PREVIEW: becomes the voice fields of `face` once PipCore carries them
    }

    /// The items are a proposal: nothing is written yet.
    var proposes: Bool {
        if case .key = accessory { return true }
        return false
    }

    /// The card says what Eti will touch: where, and the items' names. With one item the pill
    /// says it all, so the card stays away until the why lines are open (they open inside it).
    var card: RoutineLook? {
        // An offer from a saved routine names it on the card, and a result says what was skipped there.
        guard let routine, plan != nil || confidence != nil || review != nil || fromRoutine != nil ||
                skippedSummary != nil || routine.items.count >= 2 || why != nil || valuesChanged else { return nil }
        return routine
    }

    /// The person just added something by voice ("make it Tuesday"): the card shows the exact
    /// values, so what changed can be read before Eti goes on.
    var valuesChanged: Bool { voice?.intent == .addInfo }

    // MARK: Voice: what the one line says, and what the mic spot shows

    /// What the pill's one line holds. Always Eti's own words: the person's words as heard stand
    /// on the small card above the pill (`heardWords`, RoutinePrompt.swift), so the pill holds still.
    enum Line: Equatable {
        /// Eti's own line: the offer, a result, or what it understood.
        case eti(String)
    }

    var line: Line {
        // `says`: a rule or a routine is being settled, and Eti's line asks or answers that.
        let own = says ?? text
        guard let voice else { return .eti(own) }
        if let intent = voice.intent {
            let summary = voice.intentSummary ?? ""
            return .eti(summary.isEmpty ? (intent == .unclear ? VoiceFace.unclearLine : own) : summary)
        }
        return .eti(own)
    }

    /// The one spot on the pill that belongs to the microphone.
    enum Mic: Equatable {
        /// No mic, or nothing to say right now: the spot is not there and the pill looks as it did before voice.
        case none
        /// The mic is on. The pill shows one steady dot for it, whatever the level and the end are.
        /// `endsAt` nil: it stays on while the offer is open, or while the talk key or the chip is held.
        case live(level: Double, endsAt: Date?)
        /// The mic is off again; Eti is working out what the words mean.
        case settling
        /// The mic is off. Holding the chip or the talk key turns it on.
        case talk
    }

    var mic: Mic {
        guard let voice, voice.micAvailable else { return .none }
        if voice.listening { return .live(level: voice.level, endsAt: voice.listenEndsAt) }
        switch voice.intent {
        case nil: return (voice.heard ?? "").isEmpty ? .talk : .settling
        case .unclear: return .talk        // not caught: the keys work, and so does one more try
        case .approve, .decline, .narrow, .addInfo: return .none
        }
    }

    /// A changed offer is a new offer: it still waits for a yes (the real table routine).
    var changeNeedsYes = false

    /// Eti understood an answer and goes on by itself: the yes key is no longer a question.
    var answered: Bool {
        switch voice?.intent {
        case .narrow where changeNeedsYes, .addInfo where changeNeedsYes: return false
        case .approve, .decline, .narrow, .addInfo: return true
        case .unclear, nil: return false
        }
    }

    /// Items are being written right now.
    var runs: Bool {
        if case .progress = accessory { return true }
        return false
    }
}

/// Three short lines: what, the reason, where it was learned. Empty lines are not drawn.
struct WhyLook: Equatable {
    var what: String
    var reason: String
    var source: String
}

/// The view's copy of PipCore's `RoutineFace`: where a routine's work goes and how far each item is.
/// The same shape for every routine: rows in Numbers, reminders, calendar events, mail drafts.
struct RoutineLook: Equatable {
    /// PipCore's states: pending; written (in the app, not read back yet); verified (read back and
    /// equal to what was proposed; only these count as progress); failed.
    typealias ItemState = TablePreview.Row.State

    struct Item: Equatable, Identifiable {
        var id: String
        /// The item's name, e.g. "INV-205 Larkspur Tea". The only thing the card shows by default.
        var label: String
        /// The exact values, e.g. "€1,240.00 · 14 Dec · A6:D6". Drawn only while the why lines are open.
        var detail: String
        var state = ItemState.pending
    }

    /// App and place, e.g. "Numbers · Invoice log" or "Reminders · Follow-ups".
    var destination: String
    /// The exact spot inside that place, e.g. "Invoices · A6:D8". May be empty. Drawn with the details.
    var destinationDetail = ""
    var items: [Item]
    var remainingCount: Int
    var learnedFrom: [String]
    var verifiedRunCount: Int?
    var verifiedCount: Int
    var elapsedMS: Int?
}

extension RoutineLook {
    /// The engine's review as the card draws it. Nothing is copied that the face does not carry.
    /// The destination is one short line ("Numbers · Desk"); the cells come with the details.
    init(_ face: RoutineFace) {
        self.init(destination: TableSpot(face.destination).short,
                  destinationDetail: TableSpot.span(face.items.map(\.range)),
                  items: face.items.map { Item(id: $0.id, label: $0.shortName, detail: $0.detail, state: $0.state) },
                  remainingCount: face.remainingCount, learnedFrom: face.learnedFrom,
                  verifiedRunCount: face.verifiedRunCount, verifiedCount: face.verifiedCount,
                  elapsedMS: face.elapsedMS)
    }
}

/// Where a table run goes, read from the engine's destination "document › sheet › table".
/// The document is a full file path there. Only its name is ever shown; the path stays off screen.
struct TableSpot: Equatable {
    /// The document on disk, when the engine named one by its path.
    var file: URL?
    var document: String
    var sheet: String
    var table: String

    init(_ destination: String) {
        let parts = destination.components(separatedBy: " › ")
        let first = parts.first ?? ""
        if first.hasPrefix("/") {
            let url = URL(fileURLWithPath: first)
            file = url
            document = url.deletingPathExtension().lastPathComponent
        } else {
            document = first
        }
        sheet = parts.count > 2 ? parts[1] : ""
        table = parts.count > 1 ? parts[parts.count - 1] : ""
    }

    /// The place's own name: the table, or the document when the engine names no table.
    var name: String { table.isEmpty ? document : table }
    /// One short line for the card and VoiceOver, e.g. "Numbers · Desk".
    var short: String { app + " · " + name }
    var app: String { Self.app(for: file) }

    /// What the person calls the place: the app for Numbers, the kind of file for a named saved file.
    static func app(for file: URL?) -> String {
        switch file?.pathExtension.lowercased() {
        case "xlsx": return "Excel file"
        case "docx": return "Word file"
        case "csv", "tsv": return "CSV file"
        case "txt": return "Text file"
        case "md", "markdown": return "Markdown file"
        case "rtf": return "RTF file"
        default: return "Numbers"
        }
    }

    /// "A3:C3", "A4:C4", "A5:C5" → "A3:C5". Rows that do not follow each other stay a list.
    static func span(_ ranges: [String]) -> String {
        func cell(_ text: Substring) -> (column: String, row: Int)? {
            let column = text.prefix(while: \.isLetter)
            guard !column.isEmpty, let row = Int(text.dropFirst(column.count)) else { return nil }
            return (String(column), row)
        }
        let rows = ranges.compactMap { range -> (from: String, to: String, row: Int)? in
            let ends = range.split(separator: ":")
            guard ends.count == 2, let a = cell(ends[0]), let b = cell(ends[1]), a.row == b.row else { return nil }
            return (a.column, b.column, a.row)
        }
        guard rows.count == ranges.count, rows.count > 1, let first = rows.first, let last = rows.last,
              rows.allSatisfy({ $0.from == first.from && $0.to == first.to }),
              zip(rows, rows.dropFirst()).allSatisfy({ $1.row == $0.row + 1 }) else {
            return ranges.joined(separator: ", ")
        }
        return "\(first.from)\(first.row):\(last.to)\(last.row)"
    }
}

extension TablePreview.Row {
    /// The first value that is not the key itself, e.g. "Reed" beside "J24".
    var firstValue: String? { values.first { !$0.isEmpty && $0 != caseID } }
    /// What the card and the window call the row: its key and its first value, "J24 Reed".
    var shortName: String { [caseID, firstValue ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }
}

/// PREVIEW copy of the planned voice fields of `PillFace`: is the microphone on, how loud is it,
/// what was heard, and what Eti made of it. The backend fills these; the views only draw them.
///
/// While an offer is on screen Eti listens by itself (`listening`; `listenEndsAt` is nil then).
/// Words arrive in `heard` while they are spoken; `heardFinal` closes them; then `intent` and
/// `intentSummary` say what Eti understood ("Yes, all 3", "Only INV-205, INV-206", "Tuesday instead").
/// Narrowing changes `RoutineLook.items`, added info changes their `detail`.
struct VoiceFace: Equatable {
    enum Intent: Equatable {
        case approve
        case decline
        /// Fewer items than offered ("only the first two").
        case narrow
        /// The same items with something changed ("make it Tuesday").
        case addInfo
        /// Heard, not understood. The keys still work.
        case unclear
    }

    /// The microphone is on right now. The pill shows it for exactly as long as this is true.
    var listening = false
    /// How loud the input is, 0 to 1.
    var level = 0.0
    /// When listening ends by itself. nil while the talk key or the chip is held.
    var listenEndsAt: Date?
    /// The words heard so far.
    var heard: String?
    var heardFinal = false
    var intent: Intent?
    /// One short line for the pill: what Eti understood.
    var intentSummary: String?
    /// false: no microphone, or the person turned it off. The pill then has no mic spot at all.
    var micAvailable = true

    /// The pill's line for `.unclear` when the backend sends no summary.
    static let unclearLine = "Didn't catch that"
}

/// What the person does with the talk chip or the talk key. Sent to the backend; the answer
/// comes back as `VoiceFace`.
enum TalkEvent: Equatable {
    /// Held down: listen for as long as it is held.
    case press
    /// Let go: that was everything.
    case release
    /// Let go beside the chip, or the wave-off key while holding: forget what was heard.
    /// A click on the live wave also sends this: stop listening now.
    case cancel
}

/// "Listen after offers" in Settings. Off: the microphone is never
/// opened and the pill has no mic chip (`micAvailable` false). UI only for now: the demo reads it.
enum VoiceSetting {
    static let listenAfterOffersKey = "listenAfterOffers"
    /// true while no real microphone is connected: Settings then says so. The table review and the
    /// reminder offer listen for real now (PipCore's OfferInput on MacVoice).
    static let previewOnly = false
}
