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

    /// Brings the tables' app forward before anything is written. `--demo-table` has no app to bring.
    var bringFront: () async -> Bool = { await TableRoutine.bringNumbersFront() }
    /// Saves a limit the person said while a review is up. false: it could not be saved.
    var keepLimit: @Sendable (AmountLimit) -> Bool = { _ in false }
    /// Reads a spoken change the rules don't know. nil: no model is allowed or none answered.
    var interpret: (@Sendable (String, TablePreview) async -> TableChange?)?

    private(set) var stage = Stage.off
    private(set) var batch: TableBatch?
    private var run: TableRun? {
        // The window keeps the last approved run, with the batch that holds its rows. An offer never
        // replaces it: a later review that is only asked (then withdrawn or waved off) must not take
        // the earlier run's Undo away.
        didSet {
            guard let run, let batch, stage != .off, stage != .review else { return }
            if kept?.run.id == run.id { kept?.run = run } else { kept = Latest(run: run, batch: batch) }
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
        /// Undo removed the verified rows.
        var undone = false
        /// The closing line of an Undo that left something to look at.
        var note: String?
    }
    /// The last approved run and its Undo. It outlives the pill and any later offer.
    private(set) var kept: Latest?
    /// What the window tells: the review on the pill while one is asked, else the last approved run.
    var latest: Latest? {
        if stage == .review, let run, let batch { return Latest(run: run, batch: batch) }
        return kept
    }
    /// The steps of work Eti recognised. nil: the offer comes from a row the person typed.
    private(set) var plan: PlanLook?
    private var process: KnownProcess?
    private var mailIsOpen = false
    /// Checked rows that already had their pause.
    private var paused = 0
    static let followSeconds = 0.6
    /// Frames the window Eti is changing, so it is always clear who does it.
    private let frame = WorkFrame()

    /// Only for a real Numbers document: a saved file has no window, the demo has no app.
    private func showWork(_ text: String) {
        guard run?.preview.destination.contains(".numbers › ") == true else { return }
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
            input?.onStatus = { [weak self] status in self?.heard(status) }
            input?.onInstruction = { [weak self] note in self?.instructed(note) }
        }
    }
    private var voice: VoiceFace?
    /// A spoken change is being read. A yes waits for the changed rows.
    private var changing = false
    /// What Eti made of the last words, shown until the mic opens again.
    private var understood: (VoiceFace.Intent, String?)?

    static let resultSeconds = PillMachine.doneSeconds
    static let noteSeconds = PillMachine.shortSeconds
    static let nudgeSeconds = 6.0

    var isOnScreen: Bool { stage != .off }
    /// Rows are being written or removed: nobody else may read or change the batch's tables now.
    var isBusy: Bool { stage == .working || stage == .undoing }
    /// The review on the pill, if one is.
    var reviewID: TableRun.ID? { stage == .review ? run?.id : nil }
    var question: TableQuestion? { stage == .review ? run?.question : nil }
    /// Yes, why and wave-off while the review is up; wave-off is Stop while rows are written.
    var keys: [PillKey] {
        switch stage {
        case .review: return voice?.micAvailable == true ? PillKey.basic + [.speak] : PillKey.basic
        case .working: return PillKey.basic
        case .nudge: return [.waveOff]
        default: return []
        }
    }
    /// The talk key or the chip is held: the wave-off key then forgets the words instead.
    var isTalking: Bool { voice?.listening == true && voice?.listenEndsAt == nil }

    // MARK: From the watcher

    /// A new review from the engine. A newer review replaces one that is still only an offer.
    func offer(_ review: TableRun, from batch: TableBatch, as work: KnownWork.Current? = nil) {
        guard review.phase == .review, stage == .off || stage == .review || stage == .nudge, mayShow() else { return }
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
        publish()
        guard let input else { return }
        // A question isn't an offer to save. Keep push-to-talk, never speak sheet labels.
        input.show(.table(review.id), cue: review.question == nil ? .rows(review.preview.rows.count) : nil)
        heard(input.status)          // an unchanged status sends no update, but this pill needs it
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
    func withdraw() {
        guard stage == .review else { return }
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

    /// Controls must capture the id when presenting the question. A delayed click
    /// must never pick a field in a later question or approve the revised review.
    func answer(_ id: TableRun.ID, choice: TableQuestion.Choice) {
        guard reviewID == id, question != nil, let batch else { return }
        input?.cancel()
        Task {
            let result = await batch.answer(id, choice: choice)
            guard reviewID == id else { return }
            guard let result else { return withdraw() }
            showRevision(result)
        }
    }

    /// ⌃⏎ or a click. Only the review the person sees is approved, by its own id.
    func accept() {
        guard stage == .review, !changing, let batch, let review = run, review.face.clickAccepts else { return }
        stage = .working
        whyPinned = false
        nodNext = true
        step()
        input?.show(nil)
        voice = nil
        let id = review.id
        Task {
            guard await self.bringFront() else {
                // Nothing written: keep the same offer up, so a second ⌃⏎ (from Numbers) still works.
                self.stage = .review
                self.publish()
                return
            }
            let result = await batch.approve(id) { [weak self] progress in
                await self?.progressed(progress)
                await self?.letThemFollow(progress)
            }
            await self.openMail(after: result)
            self.finished(result)
        }
    }

    /// The wave-off key and the ×: away with the offer, Stop while working, away with a result.
    func waveOff() {
        switch stage {
        case .review:
            guard let batch, let id = run?.id else { return leave(finished: false) }
            step()
            Task {
                let dismissed = await batch.dismiss(id)
                guard self.stage == .review, self.run?.id == id else { return }
                guard let dismissed else { return self.leave(finished: false) }
                self.wavedOff = true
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
        case .result, .note, .nudge:
            // Do not take Undo away from under the pointer.
            if inside { step() } else { leaveLater(Self.noteSeconds) }
        case .off, .working, .undoing:
            break
        }
    }

    /// A click on a row of the card: the person does this one. The review gets a new id, so a yes
    /// to the old rows is void. The last row stays; the × is the no to all of them.
    func leaveOut(_ item: String) {
        guard stage == .review, !changing, let batch, let shown = run,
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
            self.input?.show(.table(revised.id))
            self.publish()
        }
    }

    /// Removes exactly the verified rows, after the engine checked that nobody changed them.
    func undo() {
        guard stage == .result, let batch, let done = run, done.face.accessory == .undo else { return }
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
        guard stage == .review, let input else { return }
        switch event {
        case .press: input.press()
        case .release: input.release()
        case .cancel: input.cancel()
        }
    }

    private func heard(_ status: OfferInput.Status) {
        guard stage == .review, let face = Understood.voice(status, understood) else {
            if voice != nil { voice = nil; publish() }
            return
        }
        if status.listening { understood = nil }
        voice = face
        publish()
    }

    /// PipCore answers the words for this exact review. A plain yes then goes the yes key's way
    /// (`accept`, which approves the run on the pill by its own id); a plain no is the wave-off key.
    private func instructed(_ note: Instruction) {
        guard stage == .review, let batch, let shown = run, note.target == .table(shown.id) else { return }
        if note.intent == .stop { return waveOff() }
        understood = Understood.face(note.intent)
        if case .edit = note.intent { changing = true }
        Task {
            defer { self.changing = false }
            let reply = await batch.respond(to: note, today: DayDate(date: Date()), keep: keepLimit, interpret: interpret)
            self.changing = false
            guard self.stage == .review, self.run?.id == shown.id else { return }
            switch reply {
            case .explanation:
                self.understood = nil
                self.whyPinned = true                     // the why lines say it
            case .approve:
                self.accept()
                guard self.stage == .review else { return }
                self.understood = (.unclear, nil)         // this review cannot be approved as it is
            case .review(let revised):
                // A new review with a new id. The old approval is gone; the values open so the
                // change can be read before a yes.
                return self.showRevision(revised)
            case .stopped:
                return self.leave(finished: false)       // the engine dropped the review
            case .pending, .stale, .unavailable:
                self.understood = (.unclear, nil)
            }
            if let status = self.input?.status { self.heard(status) } else { self.publish() }
        }
    }

    private func showRevision(_ revised: TableRun) {
        if question != nil { understood = nil }
        run = revised
        follow(revised)
        if revised.needsClarification { understood = (.unclear, nil) }
        whyPinned = true
        // Never start a second automatic listening window after an answer.
        input?.show(.table(revised.id))
        if let status = input?.status { heard(status) }
        publish()
    }

    /// The rule changed in the window: the review on the pill follows it, with a new id and a fresh yes.
    func limitChanged() {
        guard stage == .review, let batch, let shown = run else { return }
        Task {
            let revised = await batch.applyLimit(shown.id)
            guard self.stage == .review, self.run?.id == shown.id else { return }
            guard let revised else { return self.leave(finished: false) }   // no row is left to offer
            self.run = revised
            self.follow(revised)
            self.input?.show(.table(revised.id))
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
        guard plan != nil, run.preview.remainingCount > 0, run.preview.verifiedCount > paused else { return }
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
        case .working: plan?.set(.fillTable, .running, detail: "\(good) of \(all)")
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
        showWork("Eti is filling this in · \(progress.preview.verifiedCount) of \(progress.preview.rows.count)")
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
        publish(nod: nodNext)
        nodNext = false
        leaveLater(Self.resultSeconds)
    }

    private func show(note look: PillLook) {
        note = look
        stage = .note
        publish()
        leaveLater(Self.noteSeconds)
    }

    private func leaveLater(_ seconds: Double) {
        let me = step()
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard me == self.token, !self.hovering else { return }
            self.leave(finished: true)
        }
    }

    private func leave(finished: Bool) {
        let used = batch
        let renew = finished && !wavedOff
        step()
        stage = .off
        run = nil
        note = nil
        batch = nil
        plan = nil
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
            // The engine always carries the why lines; the pill opens them on hover or the why key.
            if stage != .review || !(whyPinned || hovering) { look.why = nil }
            if stage == .review {
                look.voice = voice
                look.canDropRows = run.preview.rows.count > 1 && !run.needsClarification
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
