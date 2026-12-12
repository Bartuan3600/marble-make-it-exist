import AppKit
import PipCore

/// The real table routine on the pill: one review from PipCore's `TableBatch`, its run, Stop and Undo.
///
/// The engine decides every word, every tick and every check (`TableRun.face`). This class only
/// forwards what the person does (yes, wave-off/Stop, Undo, why, hover) to the batch that made the
/// review, and keeps the pill's timing: the why lines open on hover or the why key, a result stays
/// 30 s with Undo, a short note 3 s. `TableWatcher` finds the tables and brings the reviews.
@MainActor
final class TableRoutine {
    enum Stage: Equatable {
        case off
        /// The engine's review is on the pill. Nothing is written.
        case review
        /// Approved: the engine writes and reads back row by row.
        case working
        /// Done, stopped or failed. Undo is there while rows were verified.
        case result
        case undoing
        /// One closing line (waved off, undone, Undo refused). No buttons.
        case note
        /// One quiet line about something Eti noticed and cannot do. Only the ×.
        case nudge
    }

    /// The look to draw (nil: nothing), and whether the dog nods (on yes).
    var onChange: (PillLook?, _ nod: Bool) -> Void = { _, _ in }
    /// The pill is free for a table review (no demo on screen).
    var mayShow: () -> Bool = { true }
    /// Nothing else is on the pill, not even a mail offer.
    var mayNudge: () -> Bool = { true }
    /// A run left the pill. The engine keeps one finished run per batch, so the watcher gives the
    /// batch a fresh start. Not called after a wave-off: that answer holds for the day.
    var onFinished: (TableBatch) -> Void = { _ in }

    /// What the person said to an offer for known work: yes (every row was checked), no, or Undo.
    var onAnswer: (KnownProcess, HabitBook.Answer) -> Void = { _, _ in }

    /// Brings the tables' app forward before anything is written. `--demo-table` has no app to bring.
    var bringFront: () async -> Bool = { await TableRoutine.bringNumbersFront() }
    /// Reads a spoken change the rules don't know. nil: no model is allowed or none answered.
    var interpret: (@Sendable (String, TablePreview) async -> TableChange?)?

    var savedRoutines: SavedRoutineBook?
    var onRoutinesChanged: () -> Void = {}
    private(set) var candidate: RoutineCandidate?
    private struct ProposedRule {
        let text: String
        let scope: RuleScope
        let andRun: Bool
    }
    private var proposed: ProposedRule?
    private var routineNotice: String?
    private var suggestedName: String?

    /// Never spend a first observation while the previous offer still owns the pill.
    var canObserve: Bool {
        (stage == .off || stage == .review || stage == .nudge) && !changing && !dismissing && mayShow()
    }
    var hasRoutinePrompt: Bool { proposed != nil || run?.fromRoutine != nil }

    private(set) var stage = Stage.off
    private(set) var batch: TableBatch?
    private var run: TableRun? {
        // The window keeps the last approved run, with the batch that holds its rows. An offer never
        // replaces it: a later review that is only asked (then withdrawn or waved off) must not take
        // the earlier run's Undo away.
        didSet {
            guard let run, let batch, stage != .off, stage != .review else { return }
            if kept?.run.id == run.id { kept?.run = run } else { kept = Latest(run: run, batch: batch, process: process) }
        }
    }
    /// The newest run for the window. It stays after the pill left, with the batch that made it:
    /// that batch still holds the run, so Undo keeps working from the window.
    struct Latest {
        /// Names the run in the saved list (`TableRunBook`).
        let id = UUID().uuidString
        let startedAt = Date()
        var run: TableRun
        let batch: TableBatch
        /// The known work it was. nil: learned from a typed row.
        var process: KnownProcess?
        /// Undo removed the verified rows.
        var undone = false
        /// The closing line of an Undo that left something to look at.
        var note: String?
    }
    /// The last approved run and its Undo. It outlives the pill and any later offer.
    private(set) var kept: Latest?
    func forgetKept() { if !isBusy { kept = nil } }
    /// What the window tells: the review on the pill while one is asked, else the last approved run.
    var latest: Latest? {
        if stage == .review, let run, let batch { return Latest(run: run, batch: batch) }
        return kept
    }
    /// The steps of work Eti recognised. nil: the offer comes from a row the person typed.
    private(set) var plan: PlanLook?
    private var reviewWork: KnownWork.Current?
    private var process: KnownProcess?
    /// The known work of the offer or run on the pill.
    var offered: KnownProcess? { process }
    private var mailIsOpen = false
    /// Checked rows that already had their pause.
    private var paused = 0
    static let followSeconds = 0.6
    /// Frames the window Eti is changing, so it is always clear who does it.
    private let frame = WorkFrame()

    /// Only for a real Numbers document: a saved file has no window, the demo has no app.
    private func showWork(_ text: String) {
        guard let destination = run?.preview.destination, destination.contains(".numbers › "),
              !destination.hasPrefix("/Demo/") else { return }
        frame.show(text, in: NumbersApp.ids)
    }
    private var note: PillLook?
    private var whyPinned = false
    private var hovering = false
    private var nodNext = false
    /// The person waved the review off. The engine keeps that answer for the day, so the batch stays.
    private var wavedOff = false
    /// Counts up whenever a new step begins; a sleeping older timer then does nothing.
    private var token = 0

    /// PipCore's voice input for the review on the pill (`OfferInput` on `MacVoice`). The first
    /// review with "Listen after offers" on lets macOS ask for the microphone and speech recognition;
    /// without them there is no mic chip and only the keys work. A plain spoken yes takes the yes
    /// key's path (`accept`) for the review it was said to; a plain no is the wave-off key.
    var input: OfferInput? {
        didSet {
            input?.canResumeListening = { [weak self] in
                guard let self else { return false }
                return self.watchingVoiceWindow && !self.windowLeft && !self.dismissing && self.canListen()
            }
            input?.onStatus = { [weak self] status in self?.heard(status) }
            input?.onInstruction = { [weak self] note in self?.instructed(note) }
        }
    }
    private var voice: VoiceFace?
    /// A spoken change is being read. A yes waits for the changed rows.
    private var changing = false
    /// What Eti made of the last words, shown until the mic opens again.
    private var understood: (VoiceFace.Intent, String?)?

    /// A finished result leaves by itself after this long. Undo stays in the window after that.
    static let resultSeconds = 8.0
    /// What a result still gets, at least, when the pointer leaves it.
    static let resumeSeconds = 2.0
    /// When the result on the pill leaves by itself. nil: no countdown runs (paused, or a question is up).
    private var resultEnds: Date?
    /// What was left of the countdown when the pointer came over the result.
    private var resultLeft: Double?
    static let noteSeconds = PillMachine.shortSeconds
    /// How long the pill says "Saved ✓".
    static let savedSeconds = 2.0
    static let nudgeSeconds = 6.0

    var isOnScreen: Bool { stage != .off }
    /// Rows are being written or removed: nobody else may read or change the batch's tables now.
    var isBusy: Bool { stage == .working || stage == .undoing }
    /// The review on the pill, if one is.
    var reviewID: TableRun.ID? { stage == .review ? run?.id : nil }
    /// Yes, why and wave-off while the review is up; wave-off is Stop while rows are written.
    var keys: [PillKey] {
        switch stage {
        case .review: return voice?.micAvailable == true ? PillKey.basic + [.speak] : PillKey.basic
        case .result where candidate != nil:
            return voice?.micAvailable == true ? [.yes, .waveOff, .speak] : [.yes, .waveOff]
        // A result: the wave-off key closes it, like its ×. The yes key is a treat after a good one.
        case .result: return takesTreat ? [.yes, .waveOff] : [.waveOff]
        case .working: return PillKey.basic
        case .nudge: return [.waveOff]
        default: return []
        }
    }
    /// A finished run is on the pill and nothing is asked: the yes key is a treat for Eti (Treat.swift).
    /// Never while "Save as a routine?" is up: there the yes key saves.
    var takesTreat: Bool { stage == .result && candidate == nil && run?.face.mood == .done }
    /// What the yes key is on a finished run. `saveWaits`: there is something to save; `asked`: the
    /// pill shows the question. With the question up it is always Save, never a treat.
    static func yesKeyIsTreat(takesTreat: Bool, saveWaits: Bool, asked: Bool) -> Bool {
        if saveWaits { return !asked }
        return takesTreat
    }
    /// The pill shows "Save as …?" right now (the UI shows the result alone first). Before that
    /// nothing may answer the question: not the yes key, not Esc, not a spoken "save".
    var saveAsked: () -> Bool = { true }
    /// Esc, the wave-off key and the ×. On the save question it is Not now (the rows stay). Before
    /// the question is on screen there is nothing to decline: it closes the result, like any result.
    func escape() {
        if candidate != nil, saveAsked() { declineSave() } else { waveOff() }
    }
    static func bookHolds(_ candidate: RoutineCandidate, in book: SavedRoutineBook) -> Bool {
        book.contains(candidate)
    }

    /// Eti heard praise while the microphone was on anyway. UI only.
    var onPraise: () -> Void = {}
    /// The talk key or the chip is held: the wave-off key then forgets the words instead.
    var isTalking: Bool { input?.holdingTalkKey == true }

    /// The watcher owns foreground checks. Losing the document cancels the capture,
    /// including any in-flight recognition callback, without losing the run's Undo.
    var canListen: () -> Bool = { true }
    var numbersInFront: () -> Bool = {
        NumbersApp.ids.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
    }
    private var windowLeft = false
    private var dismissing = false
    var watchingVoiceWindow: Bool {
        (stage == .review || candidate != nil) && input?.listenWhileVisible == true
    }

    func leftVoiceWindow(reason: String = "windowLeft") {
        guard !windowLeft else { return }
        if input?.status.listening == true { Log.write("voice table closed: " + reason) }
        windowLeft = true
        input?.show(nil)
        voice = nil
        understood = nil
        if stage == .review || candidate != nil { publish() }
    }

    /// The watcher has checked both the front app and the exact document and sheet.
    func returnedToVoiceWindow() {
        guard windowLeft, !dismissing, !changing, watchingVoiceWindow, canListen(), let run else { return }
        windowLeft = false
        listen(for: run)
    }

    private func listen(for review: TableRun, cue: OfferCue? = nil) {
        guard !windowLeft else { Log.write("voice table windowLeft"); return }
        guard canListen() else {
            Log.write("voice table windowInactive")
            leftVoiceWindow()
            return
        }
        guard let input else { Log.write("voice table noInput"); return }
        if cue == .confirmRule || cue == .saveRoutine, let cue {
            input.showPrompt(.table(review.id), cue: cue)
        } else {
            input.show(.table(review.id), cue: cue)
        }
        heard(input.status)
    }

    /// A recognized question can leave the same prompt on screen. Resume on the
    /// existing review, with no spoken cue or new permission request.
    private func listenAgain() {
        guard let run, !windowLeft, canListen(), let input, input.listenWhileVisible,
              input.listenAfterOffers, !input.status.listening,
              stage == .review || candidate != nil else { return }
        input.show(nil)
        listen(for: run)
    }

    // MARK: From the watcher

    /// Re-read the exact batch on the pill, even when its activity signal has
    /// expired or another source is open. An edit always needs a fresh approval.
    func refreshReview(isOff: (TableRun) -> Bool) async {
        guard canObserve, let batch, let id = reviewID else { return }
        let next = await batch.observe()
        let visible = await batch.visibleReviewID
        guard !Task.isCancelled, canObserve, self.batch === batch, reviewID == id, visible != id else { return }
        guard let next, next.id == visible, !isOff(next) else {
            withdraw(reason: "reviewChanged")
            if let next { await batch.stop(next.id) }
            else if let summary = await batch.nothingLeftSummary { nudge(summary) }
            return
        }
        Log.write("tables: refreshed review of \(next.preview.rows.count) row(s)")
        offer(next, from: batch, as: reviewWork)
    }

    /// A new review from the engine. A newer review replaces one that is still only an offer.
    func offer(_ review: TableRun, from batch: TableBatch, as work: KnownWork.Current? = nil) {
        guard review.phase == .review, stage == .off || stage == .review || stage == .nudge, mayShow() else { return }
        if stage == .review, self.batch === batch, run?.id == review.id { return }
        let automatic = stage != .review && work == nil && review.automaticEligible &&
            review.fromRoutine != nil && !review.isRoutineCopy && !review.needsClarification &&
            review.preview.destination.lowercased().contains(".numbers › ") &&
            review.face.clickAccepts && canListen() && numbersInFront()
        if stage == .review { Log.write("voice table replacedReview") }
        candidate = nil
        suggestedName = nil
        proposed = nil
        routineNotice = nil
        reviewWork = work
        plan = work.map { PlanLook($0, review: review.preview) }
        process = work?.match.process
        mailIsOpen = false
        paused = 0
        self.batch = batch
        run = review
        whyPinned = false
        stage = .review
        step()
        understood = nil
        voice = nil
        windowLeft = false
        dismissing = false
        if automatic {
            startRun(review, batch: batch, automatic: true)
            return
        }
        publish()
        input?.listenWhileVisible = review.preview.destination.lowercased().contains(".numbers › ")
        listen(for: review, cue: .rows(review.preview.rows.count))
    }

    var canNudge: Bool { stage == .off && mayShow() && mayNudge() }

    /// Says one line and leaves by itself. There is no yes, and any real offer replaces it.
    func nudge(_ text: String) {
        guard canNudge else { return }
        note = PillLook(text: text, accessory: .dismiss, dog: .question, demo: false)
        stage = .nudge
        publish()
        leaveLater(Self.nudgeSeconds)
    }

    /// Something that matters more needs the pill.
    func endNudge() {
        if stage == .nudge { leave(finished: false) }
    }

    /// The engine no longer holds the review on the pill (the table changed, or Numbers left the
    /// front): it leaves without a word. Nothing was written.
    func withdraw(reason: String = "withdrawn") {
        guard stage == .review else { return }
        Log.write("voice table withdrawn: " + reason)
        if let batch, let id = run?.id { Task { await batch.stop(id) } }
        leave(finished: false)
    }

    /// The engine reads and writes only while Numbers is the front app. A yes or Undo may come from
    /// anywhere (global keys, voice, a click on the pill), so bring Numbers forward first.
    /// `NSRunningApplication.activate()` is ignored when a background app (like Etc.) asks, so this
    /// goes through Launch Services, which brings an app forward for anyone. True when Numbers is front.
    @discardableResult
    static func bringNumbersFront() async -> Bool {
        let id = NumbersApp.id
        func isFront() -> Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id }
        if isFront() { return true }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        for _ in 0..<30 {   // up to 1.5 s
            if isFront() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        Log.write("table: Numbers did not come to the front")
        return false
    }

    // MARK: What the person does

    /// ⌃⏎ or a click. Only the review the person sees is approved, by its own id.
    func accept() {
        guard !dismissing else { return }
        if stage == .result { return saveRoutine() }
        if proposed != nil { return confirmRule(approval: nil) }
        guard stage == .review, !changing, let batch, let review = run, review.face.clickAccepts else { return }
        startRun(review, batch: batch, automatic: false)
    }

    private func startRun(_ review: TableRun, batch: TableBatch, automatic: Bool) {
        Log.write(automatic ? "table automatic authorized" : "voice table approved")
        stage = .working
        routineNotice = nil
        whyPinned = false
        nodNext = true
        step()
        input?.show(nil)
        voice = nil
        let id = review.id
        // Decide this synchronously with the click. A switch *after* approval must
        // not steal focus back. Numbers checks the exact file and sheet on each row.
        let alreadyInNumbers = review.preview.destination.lowercased().contains(".numbers › ") && canListen()
        Task {
            if automatic {
                // A background handoff never activates Numbers. Recheck after the main-actor hop.
                guard alreadyInNumbers, !self.windowLeft, self.canListen(), self.numbersInFront() else {
                    self.stage = .review
                    self.leftVoiceWindow(reason: "automaticFocusLost")
                    self.publish()
                    return
                }
            } else if !alreadyInNumbers, await self.bringFront() == false {
                // Nothing written: keep the same offer up, so a second ⌃⏎ (from Numbers) still works.
                self.stage = .review
                self.publish()
                return
            }
            let update: @Sendable (TableRun) async -> Void = { [weak self] progress in
                await self?.progressed(progress)
                await self?.letThemFollow(progress)
            }
            let result: TableRun?
            if automatic {
                result = await batch.approveAutomatically(id, progress: update)
                self.frame.hide()
            } else {
                result = await batch.approve(id, progress: update)
                await self.openMail(after: result)
            }
            self.finished(result)
            self.onRoutinesChanged()
        }
    }

    /// The wave-off key and the ×: away with the offer, Stop while working, away with a result.
    func waveOff() {
        switch stage {
        case .review:
            guard let batch, let id = run?.id else { return leave(finished: false) }
            proposed = nil
            dismissing = true
            let closing = step()
            leftVoiceWindow(reason: "dismissed")
            Task {
                let dismissed = await batch.dismiss(id)
                guard closing == self.token, self.stage == .review, self.run?.id == id else { return }
                guard let dismissed else { return self.leave(finished: false) }
                self.wavedOff = true
                if let process = self.process { self.onAnswer(process, .no) }
                self.show(note: PillLook(dismissed.face))
            }
        case .working:
            // The engine stops between rows. The run's end (stopped, with Undo) shows it.
            guard let batch, let id = run?.id else { return }
            Task { await batch.stop(id) }
        case .result, .note, .nudge:
            leave(finished: true)
        case .off, .undoing:
            break
        }
    }

    func toggleWhy() {
        guard stage == .review else { return }
        whyPinned.toggle()
        publish()
    }

    func hover(_ inside: Bool) {
        guard hovering != inside else { return }
        hovering = inside
        switch stage {
        case .review:
            publish()
        case .result:
            // Naming has no timeout. The pointer only pauses a result's countdown: moving away
            // goes on with what was left (at least `resumeSeconds`), never with the full time again.
            if inside || candidate != nil {
                if let resultEnds { resultLeft = max(0, resultEnds.timeIntervalSinceNow) }
                resultEnds = nil
                step()
            } else {
                leaveResultLater(max(Self.resumeSeconds, resultLeft ?? Self.resultSeconds))
            }
        case .note, .nudge:
            if inside { step() } else { leaveLater(Self.noteSeconds) }
        case .off, .working, .undoing:
            break
        }
    }

    /// A click on a row of the card: the person does this one. The review gets a new id, so a yes
    /// to the old rows is void. The last row stays; the × is the no to all of them.
    func leaveOut(_ item: String) {
        guard stage == .review, proposed == nil, !changing, let batch, let shown = run,
              let row = shown.preview.rows.first(where: { $0.id == item }) else { return }
        changing = true                                   // a yes waits for the rows that are left
        Task {
            let revised = await batch.leaveOut(row.caseID, from: shown.id)
            self.changing = false
            guard self.stage == .review, self.run?.id == shown.id else { return }
            guard let revised else {
                // The tables changed under the review: it has ended, nothing was written.
                if await batch.pendingReviewID != shown.id, self.run?.id == shown.id { self.leave(finished: false) }
                return
            }
            self.run = revised
            self.follow(revised)
            self.listen(for: revised)
            self.publish()
        }
    }

    /// Removes exactly the verified rows, after the engine checked that nobody changed them.
    func undo() {
        guard stage == .result, let batch, let done = run, done.face.accessory == .undo else { return }
        candidate = nil
        input?.show(nil)
        voice = nil
        stage = .undoing
        kept?.note = nil
        step()
        publish()
        Task {
            _ = await self.bringFront()
            self.showWork("Eti is taking it back")
            let outcome = await batch.undo(done.id)
            self.frame.hide()
            guard self.stage == .undoing else { return }
            self.tell(outcome, about: done)
            self.onRoutinesChanged()
            switch outcome {
            case .removed:
                // The engine removes verified rows only. A row that failed its check may still be in
                // the table, so the pill never says "empty again" then: it names where to look.
                let unchecked = done.preview.rows.filter { $0.state == .failed || $0.state == .written }.map(\.range)
                let text = unchecked.isEmpty ? (self.mailIsOpen ? "Undone. The mail is still open, close it."
                                                                : "Undone. The rows are empty again.")
                                             : "Checked rows undone. Look at \(unchecked.joined(separator: ", "))."
                self.show(note: PillLook(text: text, accessory: .none, dog: unchecked.isEmpty ? .leaving : .question,
                                         demo: false))
            case .refused:
                self.show(note: PillLook(text: "A row was changed, so I left them.", accessory: .none, dog: .leaving, demo: false))
            case .unverified:
                self.show(note: PillLook(text: "Couldn't check the undo. Look at the table.", accessory: .none,
                                         dog: .question, demo: false))
            }
        }
    }

    /// Undo from the window. It also works after the pill left: the run goes back on the pill as
    /// its result, and from there it is the same Undo, with the same checks by the engine.
    func undoLatest() {
        guard let kept, !kept.undone else { return }
        endNudge()
        if stage == .off {
            guard mayShow() else { return }
            stage = .result
            batch = kept.batch
            run = kept.run
        }
        guard run?.id == kept.run.id else { return }
        undo()
    }

    /// What the window keeps of an Undo's outcome.
    private func tell(_ outcome: TableUndo, about done: TableRun) {
        guard kept?.run.id == done.id else { return }
        switch outcome {
        case .removed:
            kept?.undone = true
            if let process = kept?.process { onAnswer(process, .undo) }
            let unchecked = done.preview.rows.filter { $0.state == .failed || $0.state == .written }.map(\.range)
            kept?.note = unchecked.isEmpty ? nil : "Look at \(unchecked.joined(separator: ", "))."
        case .refused:
            kept?.note = "A row was changed, so I left them."
        case .unverified:
            kept?.note = "Couldn't check the undo. Look at the table."
        }
    }

    // MARK: Voice

    /// The talk chip or the talk key.
    func talk(_ event: TalkEvent) {
        guard stage == .review || candidate != nil, !windowLeft, canListen(), let input else { return }
        switch event {
        case .press: input.press()
        case .release: input.release()
        case .cancel: input.cancel()
        }
    }

    /// The person said a change together with the work ("log these, but leave out Meridian").
    func change(_ text: String) {
        guard stage == .review, let run, let note = Instruction(text, for: .table(run.id)) else { return }
        instructed(note, spoken: false)
    }

    private func heard(_ status: OfferInput.Status) {
        guard stage == .review || candidate != nil, !windowLeft, let face = Understood.voice(status, understood) else {
            if voice != nil { voice = nil; publish() }
            return
        }
        if status.listening { understood = nil }
        voice = face
        publish()
    }

    /// PipCore answers the words for this exact review. A plain yes then goes the yes key's way
    /// (`accept`, which approves the run on the pill by its own id); a plain no is the wave-off key.
    private func instructed(_ note: Instruction, spoken: Bool = true) {
        guard let batch, let shown = run, note.target == .table(shown.id), !spoken || (!windowLeft && canListen()) else { return }
        // A final answer has already passed the speech parser and approval gates.
        // Free-form edits and ambiguous "call John" phrases still need a clear cue.
        if spoken {
            let said = input?.status.heard ?? ""
            switch note.intent {
            case .name:
                guard said.range(of: #"^\s*(?:save|(?:call|name) +(?:it|this|the routine)|(?:this +)?routine +(?:called|named)) +"#,
                                 options: [.regularExpression, .caseInsensitive]) != nil else { return listenAgain() }
            case .edit(let text):
                guard PillLook.isCommand(said) ||
                    (stage == .review && Instruction.mightDescribeRoutine(text, naming: false))
                else { return listenAgain() }
            default: break
            }
        }
        if stage == .result, candidate != nil {
            guard saveAsked() else {
                // The pill still shows the result alone. Nobody was asked yet, so no answer counts.
                if case .edit(let text) = note.intent, Treat.isPraise(text) { onPraise() }
                return listenAgain()
            }
            switch note.intent {
            case .approve, .save: saveRoutine()
            case .name(let name): saveRoutine(named: name)
            case .edit(let text) where Treat.isPraise(text):
                // "Good boy": a treat. Nothing is saved or changed, and the save question stays.
                onPraise()
                listenAgain()
            case .edit(let text) where Instruction.mightDescribeRoutine(text, naming: true):
                // A model can suggest a label, never persist it. The next Yes or
                // Save applies only to the suggestion visibly attached to this result.
                Task {
                    let suggestion = await Instruction.suggestRoutine(text, naming: true)
                    guard self.stage == .result, self.run?.id == shown.id,
                          self.candidate != nil, !self.windowLeft else { return }
                    if case .name(let name) = suggestion {
                        self.suggestedName = name
                        self.routineNotice = "Say yes to save with this name."
                    } else { self.routineNotice = "Say save as followed by a name." }
                    self.publish()
                    self.listenAgain()
                }
            case .stop: declineSave()
            default:
                routineNotice = "Say save, or save as followed by a name."
                publish()
                listenAgain()
            }
            return
        }
        guard stage == .review else { return }
        if note.intent == .stop {
            // No answers the question being asked. The X and Escape instead
            // dismiss the entire offer and must never reopen the microphone.
            if proposed != nil, !changing {
                routineNotice = "Rule discarded"
                return limitChanged()
            }
            return waveOff()
        }
        guard !changing else { return }
        if proposed != nil {
            if note.intent == .approve { confirmRule(approval: note) }
            else if note.intent == .why { toggleWhy(); listenAgain() }
            else { routineNotice = "Say yes to confirm or no to cancel."; publish(); listenAgain() }
            return
        }
        routineNotice = nil
        switch note.intent {
        case .rule(let text, let scope):
            let said = input?.status.heard ?? ""
            let andRun = spoken && Instruction.requestsRunWithRule(said)
            proposeRule(text, scope: scope, andRun: andRun, for: shown, batch: batch)
            return
        case .save, .name:
            routineNotice = "Finish and verify the rows before saving."
            publish()
            listenAgain()
            return
        default: break
        }
        understood = Understood.face(note.intent)
        if case .edit = note.intent { changing = true }
        Task {
            if case .edit(let text) = note.intent, self.input?.listenWhileVisible == true,
               Instruction.mightDescribeRoutine(text, naming: false) {
                let suggestion = await Instruction.suggestRoutine(text, naming: false)
                guard self.reviewID == shown.id, !self.windowLeft else { self.changing = false; return }
                if case .rule(let rule, let scope) = suggestion {
                    self.proposeRule(rule, scope: scope, andRun: false, for: shown, batch: batch)
                    return
                }
            }
            let reply: SteeringReply
            if case .edit(let text) = note.intent, let amount = AmountLimit(phrase: text) {
                // A one-off correction never reaches the persistent rule book.
                reply = await batch.applyOnce(amount, for: shown.id).map(SteeringReply.review) ?? .stopped
            } else {
                reply = await batch.respond(to: note, today: DayDate(date: Date()), interpret: interpret)
            }
            self.changing = false
            guard self.stage == .review, self.run?.id == shown.id else { return }
            switch reply {
            case .explanation:
                self.understood = nil
                self.whyPinned = true                     // the why lines say it
            case .approve:
                guard !spoken || (!self.windowLeft && self.canListen()) else { return }
                self.accept()
                guard self.stage == .review else { return }
                self.understood = (.unclear, nil)         // this review cannot be approved as it is
            case .review(let revised):
                // A new review with a new id. The old approval is gone; the values open so the
                // change can be read before a yes.
                self.run = revised
                self.follow(revised)
                if revised.needsClarification { self.understood = (.unclear, nil) }
                self.whyPinned = true
                self.listen(for: revised)
            case .stopped:
                if let summary = await batch.nothingLeftSummary, self.reviewID == shown.id {
                    return self.show(note: PillLook(text: summary, accessory: .none, dog: .done, demo: false))
                }
                if self.reviewID == shown.id { self.leave(finished: false) }
                return
            case .pending, .stale, .unavailable:
                self.understood = (.unclear, nil)
            }
            // `heard` draws only when the microphone has something to say. A typed change has to reach
            // the card too: the yes is for the rows the person sees.
            if let status = self.input?.status { self.heard(status) }
            self.publish()
            self.listenAgain()
        }
    }

    // MARK: Rules and saved routines

    /// Preview the actual narrower rows first. A rule by itself has no authority to run.
    private func proposeRule(_ text: String, scope: RuleScope, andRun: Bool, for shown: TableRun, batch: TableBatch) {
        guard savedRoutines != nil, shown.preview.destination.lowercased().contains(".numbers › "),
              !shown.needsClarification else {
            changing = false
            routineNotice = "Rules need a Numbers review."
            publish()
            return
        }
        changing = true
        input?.show(nil)
        Task {
            let preview = await batch.previewRule(text, for: shown.id)
            self.changing = false
            guard self.reviewID == shown.id else { return }
            let actionable = SavedRoutineBook.isActionable(text)
            let next = preview ?? shown
            self.run = next
            self.follow(next)
            self.proposed = ProposedRule(text: text, scope: scope,
                                         andRun: andRun && actionable && preview != nil)
            if !actionable { self.routineNotice = "Saved as a note only if you confirm." }
            else if preview == nil { self.routineNotice = "Confirm to save only. No rows will be written." }
            self.understood = nil
            self.whyPinned = true
            self.publish()
            self.listen(for: next, cue: .confirmRule)
        }
    }

    /// The second yes addresses the displayed rule and its exact, narrowed review. If
    /// another edit changed even one row, show it again and wait for fresh approval.
    private func confirmRule(approval: Instruction?) {
        guard stage == .review, !changing, let proposed, let savedRoutines, let batch, let shown = run else { return }
        changing = true
        input?.show(nil)
        Task {
            defer { self.changing = false }
            if let approval {
                guard await batch.respond(to: approval, today: DayDate(date: Date())) == .approve,
                      !self.windowLeft, self.canListen() else {
                    if self.reviewID == shown.id { self.withdraw() }
                    return
                }
            }
            guard await batch.pendingReviewID == shown.id, self.reviewID == shown.id,
                  self.proposed != nil else { return }
            guard savedRoutines.confirm(proposed.text, scope: proposed.scope, for: shown) else {
                self.routineNotice = "Could not save this rule. Nothing was written."
                self.listen(for: shown)
                self.publish()
                return
            }
            self.onRoutinesChanged()
            let revised = await batch.applyLimit(shown.id)
            guard self.reviewID == shown.id, self.proposed != nil else { return }
            self.proposed = nil
            guard let revised else {
                let outcome = await batch.nothingLeftSummary ?? "No rows written."
                guard self.reviewID == shown.id else { return }
                self.show(note: PillLook(text: "Rule saved. " + outcome, accessory: .none, dog: .leaving, demo: false))
                return
            }
            self.run = revised
            self.follow(revised)
            self.changing = false
            if proposed.andRun, revised.preview.rows == shown.preview.rows,
               approval == nil || (!self.windowLeft && self.canListen()) {
                return self.accept()
            }
            self.routineNotice = SavedRoutineBook.isActionable(proposed.text) ? "Rule saved. Review the rows."
                : "Saved as a note. This rule cannot run yet."
            self.publish()
            self.listen(for: revised, cue: .rows(revised.preview.rows.count))
        }
    }

    /// Declining a save does not dismiss the verified result or its Undo.
    func declineSave() {
        guard stage == .result, candidate != nil else { return }
        candidate = nil
        suggestedName = nil
        routineNotice = nil
        input?.show(nil)
        voice = nil
        publish()
        leaveResultLater()
    }

    /// A name the book will take: `name` itself, or with the next free number after it when a saved
    /// routine has it (two documents with the same table names suggest the same name). nil: no such name.
    static func freeName(_ name: String, in book: SavedRoutineBook) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else { return nil }
        let taken = Set(book.all.map { $0.name.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        for number in 2...99 {
            let next = String(name.prefix(80 - " \(number)".count)) + " \(number)"
            if !taken.contains(next.lowercased()) { return next }
        }
        return nil
    }

    /// Stays on the verified result so saving (or declining) never takes Undo away.
    func saveRoutine(named name: String? = nil) {
        guard stage == .result, let candidate, let savedRoutines else { return }
        let chosen = (name ?? suggestedName ?? candidate.suggestedName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard savedRoutines.save(candidate, name: chosen) else {
            if Self.bookHolds(candidate, in: savedRoutines) {
                // This work is saved already. No name can change that: the question ends, the rows stay.
                self.candidate = nil
                suggestedName = nil
                input?.show(nil)
                voice = nil
                let note = "This is already a saved routine."
                routineNotice = note
                publish()
                leaveResultLater()
                Task {
                    try? await Task.sleep(for: .seconds(Self.noteSeconds))
                    guard self.stage == .result, self.routineNotice == note else { return }
                    self.routineNotice = nil
                    self.publish()
                }
                return
            }
            // A name the book would take, and still a no: the file could not be written.
            routineNotice = Self.freeName(chosen, in: savedRoutines) == chosen
                ? "Couldn’t save. Try again." : "Could not save. Try another short name."
            publish()
            listenAgain()
            return
        }
        self.candidate = nil
        input?.show(nil)
        voice = nil
        let saved = PillLook.savedPrefix + chosen + "”"
        routineNotice = saved
        onRoutinesChanged()
        publish(nod: true)
        leaveResultLater()
        // The pill says "Saved ✓" for a moment, then shows the result again. Undo stays on it.
        Task {
            try? await Task.sleep(for: .seconds(Self.savedSeconds))
            guard self.stage == .result, self.routineNotice == saved else { return }
            self.routineNotice = nil
            self.publish()
        }
    }

    func savedRulesChanged() {
        guard stage == .review else { return }
        routineNotice = nil
        limitChanged()
    }

    /// The rule changed in the window: the review on the pill follows it, with a new id and a fresh yes.
    func limitChanged() {
        guard stage == .review, let batch, let shown = run else { return }
        proposed = nil
        changing = true
        input?.show(nil)
        Task {
            let revised = await batch.applyLimit(shown.id)
            self.changing = false
            guard self.stage == .review, self.run?.id == shown.id else { return }
            guard let revised else {
                let summary = await batch.nothingLeftSummary
                guard self.reviewID == shown.id else { return }
                if let summary { self.show(note: PillLook(text: summary, accessory: .none, dog: .done, demo: false)) }
                else { self.leave(finished: false) }
                return
            }
            self.run = revised
            self.follow(revised)
            self.listen(for: revised)
            self.publish()
        }
    }

    // MARK: The run

    /// The last step of a plan: a prepared mail. Only after every row was read back, and never sent.
    private func openMail(after result: TableRun?) async {
        defer { if !mailIsOpen { frame.hide() } }
        guard let process, let result, plan?.steps.contains(where: { $0.work == .draftMail }) == true else { return }
        guard result.phase == .done, let mail = MailSummary(process: process, run: result) else {
            plan?.set(.draftMail, .skipped)
            plan?.set(.person, .pending, detail: nil)
            return
        }
        follow(result)
        plan?.set(.draftMail, .running)
        run = result
        publish()
        showWork("Eti checked all \(result.preview.rows.count)")
        try? await Task.sleep(for: .seconds(1))          // seen before the mail comes to the front
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        mailIsOpen = await MailDraft.open(mail, comesForward: front.map(NumbersApp.ids.contains) ?? true)
        let watching = front.map(NumbersApp.ids.contains) ?? true
        plan?.set(.draftMail, mailIsOpen ? .done : .failed,
                  detail: mailIsOpen ? (watching ? "not sent" : "waits in Mail, not sent") : "couldn’t open")
        if mailIsOpen { frame.show("Prepared by Eti · not sent", in: ["com.apple.mail"], title: mail.subject, for: 8) }
    }

    /// A whole plan runs on one yes, and a row takes Numbers a quarter of a second. A short pause after
    /// each checked row lets the person follow it and press Stop. The engine looks for Stop before the next row.
    private func letThemFollow(_ run: TableRun) async {
        guard !run.waitingForNumbers, plan != nil, run.preview.remainingCount > 0,
              run.preview.verifiedCount > paused else { return }
        paused = run.preview.verifiedCount
        try? await Task.sleep(for: .seconds(Self.followSeconds))
    }

    /// The plan follows the engine: a step is done only when its rows were read back.
    private func follow(_ run: TableRun) {
        guard plan != nil else { return }
        plan?.leftOut = run.preview.leftOutLine
        let all = run.preview.rows.count, good = run.preview.verifiedCount
        let files = plan?.steps.first { $0.work == .readDocuments }?.detail
        switch run.phase {
        case .review:
            plan?.set(.fillTable, .pending, detail: all == 1 ? "1 row" : "\(all) rows")
            return
        case .working:
            plan?.set(.fillTable, .running, detail: run.waitingForNumbers ? "Waiting for Numbers…" : "\(good) of \(all)")
        case .done: plan?.set(.fillTable, .done, detail: "\(good) of \(all)")
        case .failed, .stopped, .dismissed:
            plan?.set(.fillTable, .failed, detail: "\(good) of \(all)")
            // What is left for the person now is the row Eti could not check, not the mail.
            let open = run.preview.rows.first { $0.state == .failed || $0.state == .written }
            plan?.leave(open.map { "Check \($0.caseID) in \($0.range)" } ?? "Do the other \(all - good) or start again")
        }
        plan?.set(.readDocuments, .done, detail: files)
    }

    private func progressed(_ progress: TableRun) {
        guard stage == .working else { return }
        run = progress
        if progress.waitingForNumbers {
            // The row and approval stay owned by the same batch. Stop remains live.
            frame.hide()
        } else {
            showWork("Eti is filling this in · \(progress.preview.verifiedCount) of \(progress.preview.rows.count)")
        }
        follow(progress)
        publish(nod: nodNext)
        nodNext = false
    }

    private func finished(_ result: TableRun?) {
        guard stage == .working else { return }
        guard let result else {
            // The approval no longer matched the engine's review. The engine wrote nothing.
            return show(note: PillLook(text: "That review ended. Nothing was written.", accessory: .none,
                                       dog: .leaving, demo: false))
        }
        run = result
        follow(result)
        stage = .result
        candidate = savedRoutines != nil && result.preview.destination.lowercased().contains(".numbers › ")
            ? result.candidate : nil
        // The yes key and the Save button save under the name on the card. A name that is taken
        // can never be saved, so the card never suggests one.
        if let asked = candidate, let savedRoutines {
            if Self.bookHolds(asked, in: savedRoutines) {
                candidate = nil          // saved already (while this run was up): nothing to ask
            } else if let free = Self.freeName(asked.suggestedName, in: savedRoutines), free != asked.suggestedName {
                suggestedName = free
            }
        }
        understood = nil
        if result.phase == .done, let process { onAnswer(process, .yes) }
        publish(nod: nodNext)
        if candidate != nil {
            listen(for: result, cue: .saveRoutine)
        }
        nodNext = false
        if candidate == nil { leaveResultLater() }
    }

    private func show(note look: PillLook) {
        input?.show(nil)
        voice = nil
        note = look
        stage = .note
        publish()
        leaveLater(Self.noteSeconds)
    }

    /// Starts a result's countdown. Under the pointer it waits: the time starts when the pointer leaves.
    private func leaveResultLater(_ wait: Double? = nil) {
        let seconds = wait ?? Self.resultSeconds
        if hovering {
            resultLeft = seconds
            resultEnds = nil
            step()
        } else {
            resultLeft = nil
            resultEnds = Date().addingTimeInterval(seconds)
            leaveLater(seconds)
        }
    }

    private func leaveLater(_ seconds: Double) {
        let me = step()
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard me == self.token, !self.hovering, self.candidate == nil else { return }
            self.leave(finished: true)
        }
    }

    private func leave(finished: Bool) {
        let used = batch
        let renew = finished && !wavedOff
        step()
        stage = .off
        resultEnds = nil
        resultLeft = nil
        dismissing = false
        proposed = nil
        candidate = nil
        routineNotice = nil
        run = nil
        note = nil
        batch = nil
        plan = nil
        reviewWork = nil
        process = nil
        input?.show(nil)
        voice = nil
        understood = nil
        hovering = false
        whyPinned = false
        wavedOff = false
        publish()
        if renew, let used { onFinished(used) }
    }

    @discardableResult
    private func step() -> Int {
        token += 1
        return token
    }

    private func publish(nod: Bool = false) {
        onChange(look, nod)
    }

    // MARK: What it looks like

    private var look: PillLook? {
        switch stage {
        case .off:
            return nil
        case .note, .nudge:
            return note
        case .undoing:
            return PillLook(text: "Taking it back", accessory: .none, dog: .working, demo: false,
                            routine: run?.face.routine.map(RoutineLook.init))
        case .review, .working, .result:
            guard let run else { return nil }
            var look = PillLook(run.face)
            if stage == .working, run.waitingForNumbers { look.text = "Waiting for Numbers…" }
            look.fromRoutine = run.fromRoutine
            if stage == .result {
                look.skippedSummary = run.skippedSummary
                look.dismissable = true
            }
            look.routineNotice = routineNotice
            if stage == .review, run.isRoutineCopy {
                let spot = TableSpot(run.preview.destination)
                let file = spot.file?.lastPathComponent ?? spot.document
                let location = [file, spot.sheet, spot.table].joined(separator: " › ")
                look.routineNotice = [location, routineNotice].compactMap { $0 }.joined(separator: "\n")
            }
            if let proposed {
                look.pendingRule = proposed.text + (proposed.scope == .everywhere ? " everywhere" : "")
                look.confirmRuleAndRun = proposed.andRun
            }
            if stage == .result, let candidate {
                look.saveRoutineName = suggestedName ?? candidate.suggestedName
                look.voice = voice
            }
            // The engine always carries the why lines; the pill opens them on hover or the why key.
            if stage != .review || !(whyPinned || hovering) { look.why = nil }
            if stage == .review {
                look.voice = voice
                look.changeNeedsYes = true
                look.canDropRows = proposed == nil && run.preview.rows.count > 1 && !run.needsClarification
            }
            if let plan {
                look.plan = plan
                if stage == .review, !run.needsClarification { look.text = "Looks like: \(plan.title)" }
                if case .done = run.phase, let process {
                    let n = run.preview.rows.count
                    look.text = "\(n) \(n == 1 ? process.item : process.items) logged"
                }
            }
            return look
        }
    }
}
