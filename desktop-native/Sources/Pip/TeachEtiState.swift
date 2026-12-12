import Foundation
import Observation
import PipCore

// MARK: - Teach Eti: record once → confidence match → hybrid run → review & self-heal
//
// UI models only. The backend (Maxi) fills them; the views (TeachEtiViews.swift) only draw them.
// Every type here is a plain value: Equatable, Codable and Sendable, so the same shapes travel as
// JSON from the local brain. Until the backend sends them, TeachEtiDemoFixtures plays made-up data.

/// How Eti does the work once a learned routine matches.
enum ExecutionPath: String, Codable, Sendable, CaseIterable {
    /// Straight through the document: Excel/Numbers/Word/PDF/text APIs. Read back, real Undo.
    case instantAPI = "instant_api"
    /// The app has no way in: semantic clicks and typing (AX first, coordinates last), behind SafetyGate.
    case mouseAndKeys = "mouse_and_keys"
    /// Some steps through the document, the rest with mouse and keys.
    case hybrid
    case localForm = "local_form"

    /// The long name, for the window.
    var label: String {
        switch self {
        case .localForm: return "Local web form"
        case .instantAPI: return "Instant · Document API"
        case .mouseAndKeys: return "Mouse & keys"
        case .hybrid: return "Hybrid · API + UI"
        }
    }

    /// The short name, for the badge on the card.
    var short: String {
        switch self {
        case .localForm: return "Local form"
        case .instantAPI: return "Instant"
        case .mouseAndKeys: return "Mouse & keys"
        case .hybrid: return "Hybrid"
        }
    }

    var symbol: String {
        switch self {
        case .localForm: return "rectangle.and.pencil.and.ellipsis"
        case .instantAPI: return "bolt.fill"
        case .mouseAndKeys: return "cursorarrow.click.2"
        case .hybrid: return "square.split.2x1"
        }
    }
}

/// What a recorded step holds on to, so it still works with the next document.
enum AnchorKind: String, Codable, Sendable, CaseIterable {
    /// "Column with header Amount, next empty row", not "C4".
    case tableColumn = "table_column"
    /// "Button Save in window Invoice *" through AX.
    case uiButton = "ui_button"
    /// A value copied in one app and pasted in another becomes a slot ({{slot_1}}).
    case clipboardSlot = "clipboard_slot"
    /// No accessibility tree: a small screenshot crop around the click.
    case screenshotCrop = "screenshot_crop"
    /// A recurring paragraph, placeholder or PDF field.
    case documentPattern = "document_pattern"

    var label: String {
        switch self {
        case .tableColumn: return "Table column"
        case .uiButton: return "UI button"
        case .clipboardSlot: return "Clipboard slot"
        case .screenshotCrop: return "Screenshot crop"
        case .documentPattern: return "Document pattern"
        }
    }

    var symbol: String {
        switch self {
        case .tableColumn: return "tablecells"
        case .uiButton: return "cursorarrow.click"
        case .clipboardSlot: return "doc.on.clipboard"
        case .screenshotCrop: return "viewfinder"
        case .documentPattern: return "text.alignleft"
        }
    }
}

/// One step the person showed Eti.
struct RecordedStep: Identifiable, Equatable, Codable, Sendable {
    var id: String
    /// "Excel", "Preview", "Word", "Safari".
    var appName: String
    /// What was touched, in the person's words: "Amount column", "Save button", "Total on page 1".
    var controlLabel: String
    var anchorKind: AnchorKind
    /// A keyframe screenshot crop around the click was kept (needed where AX sees nothing).
    var hasKeyframeCrop: Bool
}

/// The recording the person is making right now ("Teach Eti").
struct TeachRecordingSession: Equatable, Codable, Sendable {
    var isRecording: Bool
    var elapsedSeconds: Int
    /// Apps open and used during the recording, the focused one first.
    var activeApps: [String]
    var capturedSteps: [RecordedStep]
    /// The name the routine gets when it is saved, e.g. "PDF invoices → Excel".
    var blueprintName: String

    static let idle = TeachRecordingSession(isRecording: false, elapsedSeconds: 0, activeApps: [],
                                            capturedSteps: [], blueprintName: "")

    var stepCountText: String {
        let count = capturedSteps.count
        return "\(count) \(count == 1 ? "step" : "steps")"
    }

    var stepsLine: String { "Recording · \(stepCountText)" }

    /// "Excel + Preview": the first two apps, the rest counted.
    var appsLine: String {
        let first = activeApps.prefix(2).joined(separator: " + ")
        return activeApps.count > 2 ? "\(first) +\(activeApps.count - 2)" : first
    }

    /// "0:42"
    var elapsedText: String { String(format: "%d:%02d", elapsedSeconds / 60, elapsedSeconds % 60) }

    var cropCount: Int { capturedSteps.filter(\.hasKeyframeCrop).count }
}

/// How sure Eti is that a learned routine fits what is on screen now, and how it would do it.
struct BlueprintConfidence: Equatable, Codable, Sendable {
    /// 0...100, only when the local matcher computed it from a saved recording. nil: there is no score to show.
    var percent: Int?
    /// What the card says instead of a score: "Sample · Instant", "Bundled example · exact files".
    var label: String?
    var executionMode: ExecutionPath
    /// The signals that were true, in the person's words: "Excel + PDF open", "Amount column header".
    var matchedSignals: [String]

    /// "85% match · Instant", or the label when nothing was scored.
    var badge: String {
        guard let percent else { return label ?? executionMode.short }
        return "\(percent)% match · \(executionMode.short)"
    }
    /// "Why 85%?"
    var whyTitle: String { percent.map { "Why \($0)%?" } ?? "Why?" }
}

/// After a run, Eti looks at the result once more and fixes what is off (mouse and keys, at most twice).
enum CompletionReviewState: Equatable, Sendable {
    case idle
    /// Reading the result back: "Reading back 4 rows in Excel".
    case checking(summary: String)
    /// Fixing one thing with mouse and keys: "1 cell", attempt 1 of 2.
    case selfHealing(issue: String, attempt: Int, maxAttempts: Int)
    /// Checked; healedCount things were fixed on the way.
    case verified(summary: String, healedCount: Int)
    /// Could not be fixed: Eti offers Undo instead.
    case needsUndo(reason: String)

    /// The pill's one line.
    var pillLine: String {
        switch self {
        case .idle: return ""
        case .checking: return "Checking result…"
        case .selfHealing(let issue, let attempt, let maxAttempts):
            return "Fixing \(issue) with mouse & keys (\(attempt)/\(maxAttempts))…"
        case .verified(_, let healed):
            return healed == 0 ? "Done & checked" : "Checked & fixed \(healed)"
        case .needsUndo: return "Couldn't fix it"
        }
    }

    /// The same line in a preview, where no document is open: never "checked".
    var sampleLine: String {
        switch self {
        case .idle: return ""
        case .checking: return "Sample check…"
        case .selfHealing(_, let attempt, let maxAttempts): return "Sample fix (\(attempt)/\(maxAttempts))…"
        case .verified: return "Sample finished"
        case .needsUndo: return "Sample stopped"
        }
    }

    /// The card's quiet line under the items.
    var detail: String {
        switch self {
        case .idle: return ""
        case .checking(let summary): return summary
        case .selfHealing(let issue, let attempt, let maxAttempts):
            return "Correcting \(issue) via mouse & keys · try \(attempt) of \(maxAttempts)"
        case .verified(let summary, let healed):
            return healed == 0 ? summary : "\(summary) · \(healed) \(healed == 1 ? "fix" : "fixes")"
        case .needsUndo(let reason): return reason
        }
    }

    var symbol: String {
        switch self {
        case .idle: return "circle"
        case .checking: return "magnifyingglass"
        case .selfHealing: return "cursorarrow.click.2"
        case .verified: return "checkmark.seal"
        case .needsUndo: return "arrow.uturn.backward"
        }
    }

    var isBusy: Bool {
        switch self {
        case .checking, .selfHealing: return true
        case .idle, .verified, .needsUndo: return false
        }
    }
}

/// JSON shape: one flat object with a "phase", e.g.
/// {"phase":"self_healing","issue":"1 cell","attempt":1,"max_attempts":2}
extension CompletionReviewState: Codable {
    private enum Key: String, CodingKey {
        case phase, summary, issue, attempt, reason
        case maxAttempts = "max_attempts"
        case healedCount = "healed_count"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .phase) {
        case "checking":
            self = .checking(summary: try c.decodeIfPresent(String.self, forKey: .summary) ?? "")
        case "self_healing":
            self = .selfHealing(issue: try c.decode(String.self, forKey: .issue),
                                attempt: try c.decodeIfPresent(Int.self, forKey: .attempt) ?? 1,
                                maxAttempts: try c.decodeIfPresent(Int.self, forKey: .maxAttempts) ?? 2)
        case "verified":
            self = .verified(summary: try c.decodeIfPresent(String.self, forKey: .summary) ?? "",
                             healedCount: try c.decodeIfPresent(Int.self, forKey: .healedCount) ?? 0)
        case "needs_undo":
            self = .needsUndo(reason: try c.decodeIfPresent(String.self, forKey: .reason) ?? "")
        default:
            self = .idle
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .idle:
            try c.encode("idle", forKey: .phase)
        case .checking(let summary):
            try c.encode("checking", forKey: .phase)
            try c.encode(summary, forKey: .summary)
        case .selfHealing(let issue, let attempt, let maxAttempts):
            try c.encode("self_healing", forKey: .phase)
            try c.encode(issue, forKey: .issue)
            try c.encode(attempt, forKey: .attempt)
            try c.encode(maxAttempts, forKey: .maxAttempts)
        case .verified(let summary, let healedCount):
            try c.encode("verified", forKey: .phase)
            try c.encode(summary, forKey: .summary)
            try c.encode(healedCount, forKey: .healedCount)
        case .needsUndo(let reason):
            try c.encode("needs_undo", forKey: .phase)
            try c.encode(reason, forKey: .reason)
        }
    }
}

/// The click-to-talk mic on a Teach Eti offer or review pill. Voice never starts by itself.
struct TeachVoiceLook: Equatable, Sendable {
    /// The mic is on: the chip shows a live wave. A second click stops it and saves what was said.
    var listening: Bool
    /// Stopped, waiting for the last words.
    var settling: Bool
    /// How loud the voice is, 0 to 1.
    var level: Double
}

/// What the floating pill shows while Eti records: the steps so far and the apps in use.
struct TeachPillLook: Equatable, Sendable {
    var steps: Int
    var apps: String
    var canFinish: Bool
}

// MARK: - Made-up data for previews and the demo (nothing real is read or written)

enum TeachEtiDemoFixtures {
    enum Scenario: String, CaseIterable, Identifiable, Sendable {
        /// Four PDF invoices into an Excel/Numbers log. One amount lands wrong and is fixed by mouse and keys.
        case pdfToTable
        /// Bullet notes into a Word report template.
        case notesToWord
        /// A small form with no API: only clicks and typing.
        case openForm

        var id: String { rawValue }

        var title: String {
            switch self {
            case .pdfToTable: return "PDF invoices → Excel"
            case .notesToWord: return "Notes → Word report"
            case .openForm: return "Expense form (no API)"
            }
        }
    }

    static func session(_ scenario: Scenario, recording: Bool = true) -> TeachRecordingSession {
        TeachRecordingSession(isRecording: recording, elapsedSeconds: recording ? 42 : 0,
                              activeApps: apps(scenario), capturedSteps: steps(scenario),
                              blueprintName: scenario.title)
    }

    static func apps(_ scenario: Scenario) -> [String] {
        switch scenario {
        case .pdfToTable: return ["Excel", "Preview"]
        case .notesToWord: return ["Word", "TextEdit"]
        case .openForm: return ["Safari", "Preview"]
        }
    }

    static func steps(_ scenario: Scenario) -> [RecordedStep] {
        switch scenario {
        case .pdfToTable:
            return [
                RecordedStep(id: "s1", appName: "Preview", controlLabel: "Invoice no. on page 1", anchorKind: .clipboardSlot, hasKeyframeCrop: true),
                RecordedStep(id: "s2", appName: "Excel", controlLabel: "Invoice column, next empty row", anchorKind: .tableColumn, hasKeyframeCrop: false),
                RecordedStep(id: "s3", appName: "Excel", controlLabel: "Amount column", anchorKind: .tableColumn, hasKeyframeCrop: false),
                RecordedStep(id: "s4", appName: "Excel", controlLabel: "Save button", anchorKind: .uiButton, hasKeyframeCrop: true),
            ]
        case .notesToWord:
            return [
                RecordedStep(id: "s1", appName: "TextEdit", controlLabel: "Bullet list under Done", anchorKind: .documentPattern, hasKeyframeCrop: false),
                RecordedStep(id: "s2", appName: "Word", controlLabel: "Placeholder {{summary}}", anchorKind: .documentPattern, hasKeyframeCrop: false),
                RecordedStep(id: "s3", appName: "Word", controlLabel: "Save button", anchorKind: .uiButton, hasKeyframeCrop: true),
            ]
        case .openForm:
            return [
                RecordedStep(id: "s1", appName: "Preview", controlLabel: "Total on receipt", anchorKind: .clipboardSlot, hasKeyframeCrop: true),
                RecordedStep(id: "s2", appName: "Safari", controlLabel: "Amount field", anchorKind: .screenshotCrop, hasKeyframeCrop: true),
                RecordedStep(id: "s3", appName: "Safari", controlLabel: "Category menu", anchorKind: .uiButton, hasKeyframeCrop: true),
                RecordedStep(id: "s4", appName: "Safari", controlLabel: "Receipt reference", anchorKind: .uiButton, hasKeyframeCrop: true),
            ]
        }
    }

    static func confidence(_ scenario: Scenario) -> BlueprintConfidence {
        switch scenario {
        case .pdfToTable:
            return BlueprintConfidence(label: "Sample · Instant", executionMode: .instantAPI,
                                       matchedSignals: ["Excel + PDF open", "Amount column", "1st click matched"])
        case .notesToWord:
            return BlueprintConfidence(label: "Sample · Instant", executionMode: .instantAPI,
                                       matchedSignals: ["Word + notes open", "{{summary}} found", "Same template"])
        case .openForm:
            return BlueprintConfidence(label: "Sample · Mouse & keys", executionMode: .mouseAndKeys,
                                       matchedSignals: ["Safari form open", "Receipt in Preview", "Crop matched"])
        }
    }

    /// The items the card lists for the offer.
    static func routine(_ scenario: Scenario) -> RoutineLook {
        typealias Item = RoutineLook.Item
        switch scenario {
        case .pdfToTable:
            return RoutineLook(destination: "Excel file · Invoice log", destinationDetail: "Invoices · A8:E11",
                               items: [Item(id: "INV-901", label: "INV-901 Fernhill Print", detail: "€318.50 · 16 Dec · A8:E8"),
                                       Item(id: "INV-902", label: "INV-902 Okapi Studio", detail: "€2,075.00 · 18 Dec · A9:E9"),
                                       Item(id: "INV-903", label: "INV-903 Moor & Co.", detail: "€640.00 · 19 Dec · A10:E10"),
                                       Item(id: "INV-904", label: "INV-904 Pine Labs", detail: "€1,490.00 · 21 Dec · A11:E11")],
                               remainingCount: 0, learnedFrom: ["Your recording"], verifiedRunCount: nil,
                               verifiedCount: 0, elapsedMS: nil)
        case .notesToWord:
            return RoutineLook(destination: "Word file · Weekly report", destinationDetail: "Section Summary",
                               items: [Item(id: "n1", label: "Summary paragraph", detail: "6 bullets → 1 paragraph"),
                                       Item(id: "n2", label: "Next steps list", detail: "3 items")],
                               remainingCount: 0, learnedFrom: ["Your recording"], verifiedRunCount: nil,
                               verifiedCount: 0, elapsedMS: nil)
        case .openForm:
            return RoutineLook(destination: "Safari · Expense form", destinationDetail: "expenses.local",
                               items: [Item(id: "f1", label: "Amount", detail: "€42.80"),
                                       Item(id: "f2", label: "Category", detail: "Travel"),
                                       Item(id: "f3", label: "Receipt reference", detail: "RC-204 · draft only")],
                               remainingCount: 0, learnedFrom: ["Your recording"], verifiedRunCount: nil,
                               verifiedCount: 0, elapsedMS: nil)
        }
    }

    /// The review after the run, step by step. The PDF scenario shows one self-healed cell.
    /// No app is open and no file is read, so no line may claim that something was checked.
    static func review(_ scenario: Scenario) -> [CompletionReviewState] {
        switch scenario {
        case .pdfToTable:
            return [.checking(summary: "Sample · Eti would read the rows back here"),
                    .selfHealing(issue: "1 sample cell", attempt: 1, maxAttempts: 2),
                    .verified(summary: sampleEnd, healedCount: 0)]
        case .notesToWord:
            return [.checking(summary: "Sample · Eti would read the report back here"),
                    .verified(summary: sampleEnd, healedCount: 0)]
        case .openForm:
            return [.checking(summary: "Sample · Eti would check the form here"),
                    .verified(summary: sampleEnd, healedCount: 0)]
        }
    }

    static let sampleEnd = "Sample run · nothing was written or checked"

    /// The item the PDF scenario fixes: the amount went into the date column on the first try.
    static let healedItemID = "INV-902"
}

// MARK: - The model the window and the pill read

/// Teach Eti's state on the main actor. AppModel owns one; the window reads it, the pill gets its
/// looks through onPill. Maxi's backend calls the three apply methods; until then playDemo
/// and the recording preview fill it with TeachEtiDemoFixtures (PREVIEW, nothing is written).
@MainActor
@Observable
final class TeachEtiModel {
    var session = TeachRecordingSession.idle {
        didSet {
            if oldValue.blueprintName != session.blueprintName, oldValue.isRecording,
               session.isRecording, oldValue.capturedSteps == session.capturedSteps {
                showRecordingPill()
            }
        }
    }
    /// Saved routines' names, newest first (the backend's list replaces this).
    var saved: [String] = []
    var confidence: BlueprintConfidence?
    var review: CompletionReviewState = .idle
    var scenario: TeachEtiDemoFixtures.Scenario = .pdfToTable
    /// The routine on the pill's card while an offer, a run or a review is shown.
    var routine: RoutineLook?
    /// The why lines (the signals) are open on the card.
    var whyOpen = false
    /// The pill belongs to Teach Eti right now: its clicks come here, not to the mail or table routine.
    private(set) var ownsPill = false
    /// Spoken notes on a preview, oldest first ("skip rows under €100"). Saved as notes, not applied to anything.
    /// Shown as note chips on the card; kept when the pill leaves, cleared by a new recording.
    var refinements: [String] = []
    /// The mic is on because the person clicked it.
    private(set) var voiceListening = false
    /// Stopped, waiting for the recognizer's last words.
    private(set) var voiceSettling = false
    /// The words heard so far in this click-to-talk.
    private(set) var voiceHeard = ""
    private(set) var voiceLevel = 0.0

    /// Draws a look on the pill (nil: hide it). Second value: the dog nods once. Set by AppModel.
    @ObservationIgnored var onPill: (PillLook?, Bool) -> Void = { _, _ in }
    @ObservationIgnored var mayStart: () -> Bool = { true }
    enum Command { case record, save(String), cancel, accept, dismiss, undo }
    @ObservationIgnored var onCommand: ((Command) -> Void)?
    /// The backend is connected: no made-up steps are added while recording.
    var bridge: TeachBridge?
    var live = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var script: Task<Void, Never>?
    @ObservationIgnored private var dismissal: Task<Void, Never>?
    private var pinnedSignals = false
    private var waitingForRun = false
    private var preview = false

    init() {}

    var canFinish: Bool {
        session.isRecording && !session.capturedSteps.isEmpty &&
        !session.blueprintName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canStart: Bool { (!live || (bridge?.busy == false && !ownsPill)) && !session.isRecording && !waitingForRun && !review.isBusy && mayStart() }
    var isPreview: Bool { ownsPill ? preview : !live }

    var keys: [PillKey] {
        guard ownsPill else { return [] }
        if bridge?.reviewingStep == true { return [.yes, .waveOff] }
        if session.isRecording { return canFinish ? [.yes, .waveOff] : [.waveOff] }
        if confidence != nil, review == .idle, !waitingForRun, script == nil { return PillKey.basic }
        return [.waveOff]
    }

    func handle(_ key: PillKey) {
        guard keys.contains(key) else { return }
        switch key {
        case .yes:
            if session.isRecording { finishRecording() } else { accept() }
        case .waveOff: waveOff()
        case .why:
            whyOpen.toggle()
            pinnedSignals = whyOpen
            showOffer()
        case .speak: break
        }
    }

    /// Counts up for every click-to-talk; a late result of an older one is dropped.
    @ObservationIgnored private var voiceRun = 0
    /// The pill look Teach Eti drew last, so a voice change can draw it again.
    @ObservationIgnored private var lastLook: PillLook?
    /// PipCore's on-device speech (MacVoice). Made on the first mic click only; never listens by itself.
    @ObservationIgnored private var speech: (any LocalVoice)?

    /// Another routine holds the microphone right now (mail offer, table review): the click does nothing.
    @ObservationIgnored var micBusy: () -> Bool = { false }



    // MARK: Click-to-talk improvements (never automatic)

    /// The mic chip is on the pill: a preview's offer, or its review after the run. Never on a live
    /// routine: a spoken note changes nothing there, so a mic would promise what Eti can't do.
    var voiceOffered: Bool {
        guard preview, ownsPill, !session.isRecording, confidence != nil else { return false }
        if review == .idle { return script == nil && !waitingForRun }
        return true
    }

    /// The mic button on the Teach Eti pill: first click listens, second click stops and saves the improvement.
    func toggleVoice() {
        if voiceListening { stopVoice() } else if !voiceSettling { startVoice() }
    }

    private func startVoice() {
        guard voiceOffered, !micBusy() else { return }
        if speech == nil { speech = MacVoice() }
        guard let speech else { return }
        guard speech.isAvailable else {
            // Not allowed (yet): ask once through macOS's own prompts. Listening starts only on the next click.
            if speech.canAskForAccess { speech.askForAccess {} }
            return
        }
        voiceRun += 1
        let run = voiceRun
        speech.onPreview = { [weak self] preview in
            guard let self, self.voiceRun == run, self.voiceListening || self.voiceSettling else { return }
            switch preview {
            case .level(let level): self.voiceLevel = level
            case .partial(let words): self.voiceHeard = words
            }
            self.redraw()
        }
        let started = speech.begin { [weak self] words in
            guard let self, self.voiceRun == run else { return }
            self.finishVoice(words)
        }
        guard started else { return }
        voiceListening = true
        voiceSettling = false
        voiceHeard = ""
        voiceLevel = 0
        redraw()
    }

    private func stopVoice() {
        guard voiceListening else { return }
        voiceListening = false
        voiceSettling = true
        redraw()
        speech?.end()
    }

    /// Throws away what is being said (the pill leaves, another answer comes).
    func cancelVoice() {
        guard voiceListening || voiceSettling else { return }
        voiceRun += 1
        speech?.cancel()
        voiceListening = false
        voiceSettling = false
        voiceHeard = ""
        redraw()
    }

    private func finishVoice(_ words: String?) {
        let text = (words ?? voiceHeard).trimmingCharacters(in: .whitespacesAndNewlines)
        voiceListening = false
        voiceSettling = false
        voiceHeard = ""
        voiceLevel = 0
        if !text.isEmpty {
            refinements.append(text)
        }
        redraw()
    }

    /// Draws the current Teach Eti pill again (after a voice change).
    private func redraw() {
        guard ownsPill, var look = lastLook else { return }
        look = decorate(look)
        lastLook = look
        onPill(look, false)
    }

    /// Adds the mic chip, the heard words and nothing else to a Teach Eti look.
    private func decorate(_ look: PillLook) -> PillLook {
        var look = look
        look.refinements = refinements
        guard voiceOffered else { look.teachVoice = nil; return look }
        look.teachVoice = TeachVoiceLook(listening: voiceListening, settling: voiceSettling, level: voiceLevel)
        if (voiceListening || voiceSettling), !voiceHeard.isEmpty {
            // The existing heard-words line: quiet, in quotes. micAvailable stays false, so the
            // hold-to-talk chip of the mail and table offers never appears here.
            look.voice = VoiceFace(listening: false, level: voiceLevel, listenEndsAt: nil,
                                   heard: voiceHeard.isEmpty ? nil : voiceHeard, heardFinal: voiceSettling,
                                   micAvailable: false)
        } else {
            look.voice = nil
        }
        return look
    }


    // MARK: Recording

    func startRecording(_ scenario: TeachEtiDemoFixtures.Scenario? = nil) {
        guard canStart else { return }
        cancelVoice()
        if let scenario { self.scenario = scenario }
        stopScript()
        review = .idle
        confidence = nil
        refinements = []
        routine = nil
        preview = !live
        if live {
            guard bridge != nil else { return }
            onCommand?(.record)
            return
        }
        session = TeachRecordingSession(isRecording: true, elapsedSeconds: 0,
                                        activeApps: TeachEtiDemoFixtures.apps(self.scenario), capturedSteps: [],
                                        blueprintName: self.scenario.title)
        showRecordingPill()
        ticker?.cancel()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.session.isRecording, !Task.isCancelled else { return }
                self.session.elapsedSeconds += 1
                // PREVIEW: a made-up step every few seconds until the backend sends real ones.
                if self.preview, self.session.elapsedSeconds % 2 == 0 {
                    let all = TeachEtiDemoFixtures.steps(self.scenario)
                    if self.session.capturedSteps.count < all.count {
                        self.session.capturedSteps.append(all[self.session.capturedSteps.count])
                        self.showRecordingPill()
                    }
                }
            }
        }
    }

    func cancelRecording() {
        ticker?.cancel()
        if !preview && session.isRecording { onCommand?(.cancel) }
        session = .idle
        hidePill()
    }

    /// "Save routine" in the window, or "Done" on the pill.
    func finishRecording() {
        guard canFinish else { return }
        ticker?.cancel()
        let name = session.blueprintName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !preview {
            onCommand?(.save(name))
            return
        }
        saved.removeAll { $0 == name }
        saved.insert(name, at: 0)
        session.isRecording = false
        let look = PillLook(text: "Preview saved · \(session.stepCountText)",
                            accessory: .none, dog: .done, demo: true)
        ownsPill = true
        present(look, nod: true)
        later(1.6) { [weak self] in self?.hidePill() }
    }

    // MARK: Backend (Maxi): the three shapes in the contract map to these calls

    func apply(session new: TeachRecordingSession) {
        ticker?.cancel()
        stopScript()
        preview = false
        waitingForRun = false
        confidence = nil
        routine = nil
        review = .idle
        session = new
        if new.isRecording { showRecordingPill() } else { hidePill() }
    }

    func apply(confidence new: BlueprintConfidence?, routine: RoutineLook?) {
        guard !session.isRecording, !waitingForRun, !review.isBusy else { return }
        guard ownsPill || mayStart() else { return }
        offer(new, routine: routine, preview: false)
    }

    private func offer(_ new: BlueprintConfidence?, routine: RoutineLook?, preview: Bool) {
        stopScript()
        self.preview = preview
        confidence = new
        self.routine = routine
        whyOpen = false
        pinnedSignals = false
        review = .idle
        showOffer()
    }

    func apply(review new: CompletionReviewState) {
        guard !session.isRecording else { return }
        stopScript()
        preview = false
        display(new)
    }

    private func display(_ new: CompletionReviewState) {
        waitingForRun = false
        review = new
        if new == .idle { hidePill(); return }
        showReview()
    }

    // MARK: Demo: offer → run → review → self-heal → verified (made-up items, nothing written)

    func playDemo(_ scenario: TeachEtiDemoFixtures.Scenario? = nil) {
        guard !live, canStart else { return }
        if let scenario { self.scenario = scenario }
        offer(TeachEtiDemoFixtures.confidence(self.scenario),
              routine: TeachEtiDemoFixtures.routine(self.scenario), preview: true)
    }

    func notifyMatch(_ name: String) {
        guard canStart else { return }
        preview = false
        ownsPill = true
        present(PillLook(text: "Matched \(name) · Review on Home", accessory: .none, dog: .offer, demo: false), nod: false)
        later(1.8) { [weak self] in self?.hidePill() }
    }

    func replayPill(_ title: String, detail: String? = nil, finished: Bool = false) {
        stopScript()
        preview = false
        confidence = nil
        routine = nil
        review = .idle
        waitingForRun = false
        ownsPill = true
        let card = detail.map {
            RoutineLook(destination: title, items: [.init(id: "action", label: $0, detail: $0)],
                        remainingCount: 0, learnedFrom: [], verifiedRunCount: nil, verifiedCount: 0, elapsedMS: nil)
        }
        present(PillLook(text: title, accessory: detail == nil ? .none : .key(yes: true),
                         dog: finished ? .done : (detail == nil ? .working : .offer),
                         demo: false, clickAccepts: detail != nil, routine: card), nod: false)
        if finished { later(2.5) { [weak self] in self?.hidePill() } }
    }

    /// Yes on the offer (click or ⌃⏎).
    func accept() {
        if bridge?.reviewingStep == true { bridge?.approveStep(); return }
        cancelVoice()
        guard confidence != nil, let start = routine, review == .idle, !waitingForRun, script == nil else { return }
        let scenario = self.scenario
        whyOpen = false
        pinnedSignals = false
        waitingForRun = true
        if !preview {
            guard let onCommand else { waitingForRun = false; return }
            onCommand(.accept)
            return
        }
        script = Task { @MainActor [weak self] in
            var routine = start
            for index in routine.items.indices {
                guard !Task.isCancelled, self != nil else { return }
                routine.items[index].state = .written
                self?.routine = routine
                self?.showRun(step: index + 1, of: routine.items.count, nod: index == 0)
                try? await Task.sleep(nanoseconds: 650_000_000)
                guard !Task.isCancelled else { return }
            }
            for step in TeachEtiDemoFixtures.review(scenario) {
                if case .verified = step {
                    for index in routine.items.indices { routine.items[index].state = .verified }
                    self?.routine = routine
                } else if case .selfHealing = step,
                          let bad = routine.items.firstIndex(where: { $0.id == TeachEtiDemoFixtures.healedItemID }) {
                    routine.items[bad].state = .failed
                    routine.items[bad].detail = "€2,075.00 → Amount · C9 (was in Due)"
                    self?.routine = routine
                }
                self?.display(step)
                // Keep the corrected value readable before the receipt replaces it.
                guard step.isBusy else { break }
                let delay: UInt64
                if case .selfHealing = step { delay = 2_400_000_000 } else { delay = 1_400_000_000 }
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
            }
            self?.script = nil
        }
    }

    /// No, × or Stop.
    func waveOff() {
        cancelVoice()
        if session.isRecording { cancelRecording(); return }
        if !preview && ownsPill { onCommand?(.dismiss) }
        stopScript()
        waitingForRun = false
        review = .idle
        confidence = nil
        routine = nil
        hidePill()
    }

    func undo() {
        cancelVoice()
        guard !review.isBusy, review != .idle else { return }
        if !preview { onCommand?(.undo); return }
        stopScript()
        review = .idle
        confidence = nil
        onPill(PillLook(text: "Preview reset", accessory: .none, dog: .leaving, demo: true), false)
        later(1.2) { [weak self] in self?.waveOff() }
    }

    func hover(_ inside: Bool) {
        guard confidence != nil, review == .idle, !waitingForRun, !pinnedSignals,
              script == nil, whyOpen != inside else { return }
        whyOpen = inside
        showOffer()
    }

    // MARK: Pill looks

    static func recordingLook(_ session: TeachRecordingSession) -> PillLook {
        var look = PillLook(text: session.stepsLine, accessory: .none, dog: .offer, demo: true)
        look.teach = TeachPillLook(steps: session.capturedSteps.count, apps: session.appsLine,
                                   canFinish: !session.capturedSteps.isEmpty &&
                                   !session.blueprintName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        return look
    }

    static func offerLook(_ confidence: BlueprintConfidence, routine: RoutineLook, why: Bool) -> PillLook {
        var look = PillLook(text: "Do these \(routine.items.count) again?", accessory: .key(yes: true), dog: .offer, demo: true,
                            why: why ? WhyLook(what: confidence.whyTitle, reason: "", source: "") : nil,
                            clickAccepts: true, routine: routine)
        look.confidence = confidence
        return look
    }

    static func reviewLook(_ review: CompletionReviewState, routine: RoutineLook?, confidence: BlueprintConfidence?) -> PillLook? {
        let accessory: PillLook.Accessory
        let dog: DogState
        switch review {
        case .idle: return nil
        case .checking, .selfHealing:
            accessory = .none
            dog = .working
        case .verified:
            accessory = .undo
            dog = .done
        case .needsUndo:
            accessory = .undo
            dog = .question
        }
        var look = PillLook(text: review.pillLine, accessory: accessory, dog: dog, demo: true, routine: routine)
        look.confidence = confidence
        look.review = review
        return look
    }

    private func showRecordingPill() {
        ownsPill = true
        var look = Self.recordingLook(session)
        look.demo = preview
        if preview { look.text = "Preview · \(session.stepCountText)" }
        present(look, nod: false)
    }

    private func showOffer() {
        guard let confidence, let routine else { return hidePill() }
        ownsPill = true
        var look = Self.offerLook(confidence, routine: routine, why: whyOpen)
        look.demo = preview
        present(look, nod: false)
    }

    private func showRun(step: Int, of count: Int, nod: Bool) {
        guard let routine else { return }
        ownsPill = true
        let unit = scenario == .pdfToTable ? "Row" : (scenario == .openForm ? "Field" : "Section")
        var look = PillLook(text: "\(unit) \(step) of \(count)", accessory: .progress(step: step, of: count, stop: true),
                            dog: .working, demo: true, routine: routine)
        look.confidence = confidence
        present(look, nod: nod)
    }

    private func showReview() {
        ownsPill = true
        var look = Self.reviewLook(review, routine: routine, confidence: confidence)
        look?.demo = preview
        if preview { look?.text = review.sampleLine }
        present(look, nod: false)
    }

    private func hidePill() {
        guard ownsPill else { return }
        cancelVoice()
        ownsPill = false
        lastLook = nil
        onPill(nil, false)
    }

    /// Draws a Teach Eti look, with the click-to-talk mic where it belongs.
    private func present(_ look: PillLook?, nod: Bool) {
        guard let look else { lastLook = nil; return onPill(nil, nod) }
        let shown = decorate(look)
        lastLook = shown
        onPill(shown, nod)
    }

    private func stopScript() {
        dismissal?.cancel()
        dismissal = nil
        script?.cancel()
        script = nil
    }

    private func later(_ seconds: Double, _ run: @escaping @MainActor () -> Void) {
        dismissal?.cancel()
        dismissal = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            run()
        }
    }
}
