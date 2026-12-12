import Foundation

/// Speech output never accepts document text, names, amounts or a transcript.
public enum OfferCue: Equatable, Sendable {
    case followUp, rows(Int), reviewReady, confirmRule, saveRoutine

    public var phrase: String {
        switch self {
        case .followUp: return "A follow-up is ready for review."
        case .rows(1): return "Same for the last one?"
        case .rows(let n) where (2...9).contains(n):
            return "Same for the other \(["two","three","four","five","six","seven","eight","nine"][n - 2])?"
        case .rows: return "More rows are ready for review."
        case .confirmRule: return "Keep this rule?"
        case .saveRoutine: return "Save as a routine?"
        case .reviewReady: return "Your work is ready for review."
        }
    }
}

/// `.partial`: everything heard so far in this capture (final and still-changing words), sent on every change.
public enum VoicePreview: Sendable { case level(Double), partial(String) }

/// A final transcript counts only if the words are sure enough. Confidence 0 means "not reported"
/// (on-device and streaming recognizers often report none): then the strict phrase rules decide alone.
public enum TranscriptCheck {
    public static let minimumConfidence = 0.75
    public static func accepts(_ confidences: [Double]) -> Bool {
        confidences.allSatisfy { $0 == 0 || (minimumConfidence...1).contains($0) }
    }
}

/// The end of what someone said during the automatic window, from the live level and text.
/// A clear refusal can end quickly. Leave room after "yes" for "but skip the last one".
struct UtteranceEnd {
    static let clear = Duration.milliseconds(600)
    static let unclear = Duration.milliseconds(1500)
    private var floor = Double.infinity
    private var lastActivity: ContinuousClock.Instant?
    private(set) var text = ""
    var canApprove = true
    var interrupted = false

    func accepts(_ intent: Instruction.Intent) -> Bool {
        switch intent {
        case .save, .name, .rule: return !interrupted
        case .approve: return !interrupted && canApprove
        default: return true
        }
    }

    mutating func level(_ value: Double, at now: ContinuousClock.Instant) {
        guard value.isFinite else { return }
        floor = min(floor, max(value, 0.002))
        if value > max(0.02, floor * 4) { lastActivity = now }
    }

    mutating func partial(_ words: String, at now: ContinuousClock.Instant) {
        guard words != text else { return }
        text = words
        lastActivity = now
        // A recognizer can revise or drop words at the end. Once we saw a correction,
        // a question or a refusal, a shorter final "yes" cannot authorize this capture.
        let prefix = Instruction.answer(words)
        if !Instruction.approvals.contains(where: { $0.hasPrefix(prefix) }) &&
            !Instruction.tableApprovals.contains(where: { $0.hasPrefix(prefix) }) { canApprove = false }
    }

    /// Extend only for a recent word or a level clearly above this capture's noise floor.
    func stillSpeaking(at now: ContinuousClock.Instant) -> Bool {
        guard let lastActivity else { return false }
        return now - lastActivity < Self.unclear
    }

    /// The quiet needed now: nil while nothing was said.
    func ended(at now: ContinuousClock.Instant, for target: ReviewTarget) -> Bool {
        guard let lastActivity, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        let intent = Instruction(text, for: target)?.intent
        let quiet = intent == .stop ? Self.clear : Self.unclear
        return now - lastActivity >= quiet
    }
}

@MainActor public protocol LocalVoice: AnyObject {
    var isAvailable: Bool { get }
    var unavailableReason: OfferInput.Diagnostic { get }
    var lastCaptureFailure: OfferInput.Diagnostic? { get }
    var onPreview: (@MainActor @Sendable (VoicePreview) -> Void)? { get set }
    func speak(_ cue: OfferCue)
    func speak(_ cue: OfferCue, finished: @escaping @MainActor @Sendable () -> Void)
    /// True only while macOS has not been asked yet. Never true after a no.
    var canAskForAccess: Bool { get }
    /// Shows macOS's own prompts (the person answers them). `done` runs after the last answer.
    func askForAccess(_ done: @escaping @MainActor @Sendable () -> Void)
    /// Return false if permission or recognition is unavailable.
    func begin(_ result: @escaping @MainActor @Sendable (String?) -> Void) -> Bool
    func end()
    func cancel()
}

// A final-only adapter does not claim support for microphone feedback.
public extension LocalVoice {
    // A speaker that cannot report completion may speak but must not start a capture.
    func speak(_ cue: OfferCue, finished: @escaping @MainActor @Sendable () -> Void) { speak(cue) }
    var isAvailable: Bool { false }
    var unavailableReason: OfferInput.Diagnostic { .recognizerUnavailable }
    var lastCaptureFailure: OfferInput.Diagnostic? { nil }
    var canAskForAccess: Bool { false }
    func askForAccess(_ done: @escaping @MainActor @Sendable () -> Void) {}
    var onPreview: (@MainActor @Sendable (VoicePreview) -> Void)? {
        get { nil }
        set {}
    }
}

/// A push-to-talk note requires release. The optional short window ends on a
/// final utterance or after five seconds, extending during speech up to twelve seconds.
/// Call show(nil) on pause, leaving the task or closing a review.
@MainActor public final class OfferInput {
    /// Closed vocabulary: never log a transcript, error description, URL, or review ID.
    public enum Diagnostic: String, Sendable {
        case listeningOff, hidden, repeatedOffer, waitingForCue, requestingAccess, accessGranted
        case consentOff, usageTextMissing, micNotAsked, speechNotAsked, micDenied, speechDenied
        case micRestricted, speechRestricted, recognizerUnavailable, localeUnavailable
        case inputUnavailable, engineStartFailed, analyzerFailed, recognizerFailed, captureFailed
        case noUsableAnswer, retrying, inactiveWindow, automaticStarted, automaticStopped
        case installingVoiceModel, modelReady, modelInstallFailed, usingAnalyzer, usingRecognizer
        case targetCleared, targetReplaced, silentStreamEnded, restartingSilentStream, waitingForFinal
        case analyzerEndedEmpty, analyzerUncertain, recognizerEndedEmpty
        case intentApprove, intentStop, intentWhy, intentRule, intentEdit, intentSave, intentName, rejectedAnswer
    }
    public var onDiagnostic: ((Diagnostic) -> Void)?
    /// The host revalidates the foreground document before a deferred microphone restart.
    public var canResumeListening: () -> Bool = { false }

    public enum State: Equatable, Sendable { case idle, listening, finishing, unavailable }
    public struct Status: Equatable, Sendable {
        public fileprivate(set) var state: State = .idle
        public fileprivate(set) var level = 0.0
        public fileprivate(set) var listenEndsAt: Date?
        public fileprivate(set) var heard: String?
        public fileprivate(set) var intent: Instruction.Intent?
        public fileprivate(set) var micAvailable = false
        public var listening: Bool { state == .listening }
        public var heardFinal: Bool { intent != nil }
    }
    public private(set) var status = Status() {
        didSet { if oldValue != status { onStatus?(status) } }
    }
    public var state: State { status.state }
    public var onStatus: ((Status) -> Void)? {
        didSet { if onStatus == nil && (automatic || waitingForModel != nil) { cancel() } }
    }
    public var listenAfterOffers = false {
        didSet { if !listenAfterOffers && (automatic || waitingForModel != nil) { cancel() } }
    }
    /// Only for a visible Numbers prompt whose host calls show(nil) on focus loss or dismissal.
    public var listenWhileVisible = false {
        didSet { if !listenWhileVisible && (automatic || waitingForModel != nil) && listenDeadline == nil { cancel() } }
    }
    public var holdingTalkKey: Bool { state == .listening && !automatic }

    public var speakOffers = false {
        didSet { if oldValue && !speakOffers { cancel() } }
    }
    public var onInstruction: ((Instruction) -> Void)?
    private let voice: any LocalVoice
    private var current: ReviewTarget?
    private var lastPresented: ReviewTarget?
    private var automatic = false
    private var waitingForModel: ReviewTarget?
    private var modelChangedDuringCapture = false
    private var listenDeadline: ContinuousClock.Instant?
    private var finalDeadline: ContinuousClock.Instant?
    private var generation: UInt64 = 0
    private var timeout: Task<Void, Never>?
    private var quietApproval: Task<Void, Never>?
    private struct PendingYes {
        let text: String
        let note: Instruction
    }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// The clock for the end of an utterance (tests move it by hand).
    var now: () -> ContinuousClock.Instant = { .now }
    private var utterance = UtteranceEnd()

    public init(voice: any LocalVoice) { self.voice = voice }

    #if compiler(>=6.2)
    isolated deinit {
        timeout?.cancel()
        quietApproval?.cancel()
        voice.cancel()
    }
    #else
    deinit {
        timeout?.cancel()
        quietApproval?.cancel()
        Task { @MainActor [voice] in voice.cancel() }
    }
    #endif

    /// Only provide a cue for a new, visible offer. Redraws, permission changes and
    /// corrections of the same review must never start another microphone session.
    public func show(_ target: ReviewTarget?, cue: OfferCue? = nil) {
        guard current != target else { return }
        if current != nil { onDiagnostic?(target == nil ? .targetCleared : .targetReplaced) }
        current = target
        cancel()
        guard current == target, let target else { return }
        let fresh = lastPresented != target
        lastPresented = target
        guard let cue else {
            // A revised Numbers review remains visible but must not repeat the spoken cue.
            if case .table = target, listenWhileVisible { start(automatic: true) }
            return
        }
        guard fresh, listenAfterOffers, onStatus != nil, voice.isAvailable else {
            if !fresh { onDiagnostic?(.repeatedOffer) }
            else if !listenAfterOffers { onDiagnostic?(.listeningOff) }
            else if onStatus == nil { onDiagnostic?(.hidden) }
            else {
                let reason = voice.unavailableReason
                onDiagnostic?(reason)
                if voice.canAskForAccess { askForAccess(for: target) }
                else if reason == .recognizerUnavailable { retryWhenVisible(target, attempt: 0) }
            }
            if speakOffers { voice.speak(cue) }
            return
        }
        if speakOffers {
            onDiagnostic?(.waitingForCue)
            automatic = true
            let token = generation
            let deadline = ContinuousClock.now + .seconds(8)
            voice.speak(cue) { [weak self] in
                guard let self, self.generation == token, self.current == target,
                      ContinuousClock.now < deadline else { return }
                self.start(automatic: true)
            }
        } else {
            start(automatic: true)
        }
    }

    /// A visible follow-up question on the same review gets its own capture.
    /// Invalidate the previous callback even when the table ID did not change.
    public func showPrompt(_ target: ReviewTarget, cue: OfferCue) {
        guard case .table = target, cue == .confirmRule || cue == .saveRoutine else { return }
        current = nil
        lastPresented = nil
        show(target, cue: cue)
    }

    /// The host captures the target when editing starts. Cancel on the first keystroke.
    public func type(_ text: String, for target: ReviewTarget) {
        guard target == current else { return }
        resetCapture()
        let token = generation
        status = Status(micAvailable: voice.isAvailable)
        guard target == current, token == generation else { return }
        // Typing or pasting into the correction field is separate from the save key.
        if let note = Instruction(text, for: target), note.intent != .approve { onInstruction?(note) }
    }

    public func press() { start(automatic: false) }

    /// Only a still-visible, previously failed automatic Numbers prompt can recover.
    public func resumeAfterModelReady() {
        guard case .table = current, listenWhileVisible, listenAfterOffers, onStatus != nil,
              voice.isAvailable, canResumeListening() else { return }
        // Installation may finish just before the old recognizer reports failure.
        // Never interrupt a healthy capture. Only that same generation can switch.
        if automatic, state == .listening {
            modelChangedDuringCapture = true
            return
        }
        guard let target = waitingForModel, current == target, state == .unavailable else { return }
        waitingForModel = nil
        onDiagnostic?(.retrying)
        start(automatic: true)
    }

    private func start(automatic: Bool, pending: PendingYes? = nil, retries: Int = 0, silentEnds: Int = 0) {
        guard let target = current, state != .listening, state != .finishing else { return }
        if automatic {
            guard listenAfterOffers else { onDiagnostic?(.listeningOff); return }
            guard onStatus != nil else { onDiagnostic?(.hidden); return }
            guard voice.isAvailable else {
                let reason = voice.unavailableReason
                onDiagnostic?(reason)
                if reason == .recognizerUnavailable {
                    if retries >= 2, listenWhileVisible, case .table = target {
                        let token = generation
                        unavailable()
                        if generation == token &+ 1, current == target { waitingForModel = target }
                    } else { retryWhenVisible(target, attempt: retries) }
                }
                return
            }
        }
        resetCapture()
        self.automatic = automatic
        let token = generation
        let seconds = automatic ? 5 : 12
        let start = now()
        let hardStop = start + .seconds(12)
        let continuous: Bool
        if case .table = target { continuous = automatic && listenWhileVisible }
        else { continuous = false }
        listenDeadline = continuous ? nil : start + .seconds(seconds)
        let indicator = Status(state: .listening,
                               listenEndsAt: automatic && !continuous ? Date().addingTimeInterval(Double(seconds)) : nil,
                               heard: pending?.text, micAvailable: true)
        // Publish the indicator first. Closing the review here must prevent capture.
        if automatic {
            status = indicator
            guard generation == token, state == .listening else { return }
        }
        utterance = UtteranceEnd()
        // The extra stream can capture a correction but never supply its own approval.
        // A second final "Yes" from that stream cannot bypass the quiet period.
        if pending != nil { utterance.canApprove = false }
        voice.onPreview = { [weak self] preview in
            guard let self, self.generation == token, self.current == target, self.state == .listening else { return }
            let now = self.now()
            if let deadline = self.listenDeadline, now >= deadline { return }
            switch preview {
            case .level(let value):
                if value.isFinite && value > 0.02 { self.cancelQuietApproval() }
                self.utterance.level(value, at: now)
                self.status.level = value.isFinite ? min(1, max(0, value)) : 0
            case .partial(let text):
                if !text.isEmpty { self.cancelQuietApproval() }
                guard text.unicodeScalars.count <= 280,
                      !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                else { self.utterance.interrupted = true; self.status.heard = nil; return }
                self.utterance.partial(text, at: now)
                self.status.heard = text
            }
            // Leave enough room for a complete pause after words near the deadline.
            // Avoid moving a timer on every audio buffer. Never renew a stale capture.
            if self.automatic, self.generation == token, self.state == .listening,
               let deadline = self.listenDeadline, deadline < hardStop, deadline - now < UtteranceEnd.unclear,
               self.utterance.stillSpeaking(at: now) {
                let extended = min(now + .seconds(2), hardStop)
                self.listenDeadline = extended
                self.expire(after: extended - now)
                let secondsLeft = Double((extended - now) / .milliseconds(1)) / 1000
                self.status.listenEndsAt = Date().addingTimeInterval(secondsLeft)
            }
            // The automatic window ends as soon as the person stops talking; the final words then
            // act at once. A held talk key ends only when it is let go.
            guard self.automatic, self.generation == token, self.state == .listening,
                  self.utterance.ended(at: now, for: target) else { return }
            self.finishCapture()
        }
        // Schedule before begin: a provider may synchronously report a correction.
        // The task cannot run until this MainActor turn has completed.
        if let pending {
            quietApproval = Task { [weak self] in
                do { try await Task.sleep(for: UtteranceEnd.unclear) } catch { return }
                guard !Task.isCancelled, let self, self.generation == token, self.current == target,
                      self.state == .listening, self.automatic, self.listenAfterOffers, self.onStatus != nil,
                      self.voice.isAvailable else { return }
                self.deliver(pending.note, text: pending.text)
            }
        }
        let started = voice.begin { [weak self] text in
            guard let self, self.generation == token, self.current == target else { return }
            self.cancelQuietApproval()
            if automatic, text == nil { self.onDiagnostic?(self.voice.lastCaptureFailure ?? .noUsableAnswer) }
            // An OS recognizer failure is not silence or a low-confidence answer.
            // Retire that stream once. Only a new prompt, explicit key press, or
            // completed model installation can start a fresh capture.
            if continuous, text == nil, self.voice.lastCaptureFailure == .recognizerFailed {
                let ready = self.modelChangedDuringCapture
                self.unavailable()
                if self.generation == token &+ 1, self.current == target {
                    self.waitingForModel = target
                    if ready { self.resumeAfterModelReady() }
                }
                return
            }
            // Some analyzer streams end without a single word, even after 1–3 s.
            // Silence consumes no failed-answer budget. Retire this generation before
            // restarting and back off if the service keeps ending early.
            if continuous, self.voice.lastCaptureFailure == nil, self.state == .listening,
               self.finalDeadline == nil, pending == nil, !self.utterance.interrupted,
               self.utterance.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                self.onDiagnostic?(.silentStreamEnded)
                self.cancel()
                guard self.current == target, self.listenWhileVisible, self.generation == token &+ 1 else { return }
                if self.now() - start >= .seconds(5) {
                    self.start(automatic: true)
                } else {
                    self.renewSilentStream(target, count: silentEnds)
                }
                return
            }
            // New work is only ever offered, never done, on these words: less sure words are good enough.
            var text = text
            if pending != nil, let continuation = text?.trimmingCharacters(in: .whitespaces),
               continuation.lowercased().hasPrefix("but ") {
                // A provider split “Yes, but …” in two. Rejoin it only as a correction.
                text = "Yes, " + continuation
            }
            if text == nil, case .open = target { text = self.status.heard }
            let valid = self.finalDeadline.map { ContinuousClock.now <= $0 }
                ?? (automatic && self.state == .listening && (self.listenDeadline.map { self.now() < $0 } ?? continuous))
            guard valid, let text, let note = Instruction(text, for: target),
                  self.utterance.accepts(note.intent),
                  note.intent != .approve || !automatic ||
                      Instruction.canAnswerHandsFree(text, for: target) else {
                if text != nil { self.onDiagnostic?(.rejectedAnswer) }
                // Retry a low-confidence or interrupted answer on the same visible prompt.
                // Two fresh attempts at most, including a recognizer that fails synchronously.
                if continuous, valid, retries < 2, self.voice.isAvailable {
                    self.restart(target, retries: retries + 1)
                } else if automatic { self.cancel() } else { self.unavailable() }
                return
            }
            if automatic, note.intent == .approve, self.finalDeadline == nil,
               !self.utterance.ended(at: self.now(), for: target) {
                // Some recognizers finish spontaneously, even before a single partial.
                // Their microphone has already closed. Keep listening for “but…” on a
                // new stream, and retire the original callback before starting the timer.
                self.restart(target, pending: PendingYes(text: text, note: note), retries: retries)
                return
            }
            self.deliver(note, text: text)
        }
        guard generation == token else { return }
        guard started else {
            let failure = voice.lastCaptureFailure ?? .captureFailed
            onDiagnostic?(failure)
            unavailable()
            if continuous, generation == token &+ 1 {
                retryWhenVisible(target, attempt: retries)
            }
            return
        }
        if automatic { onDiagnostic?(.automaticStarted) }
        if !continuous { expire(after: .seconds(seconds)) }
        if !automatic { status = indicator }
    }

    private func restart(_ target: ReviewTarget, pending: PendingYes? = nil, retries: Int) {
        let token = generation
        let wasContinuous = listenDeadline == nil
        cancel()
        guard current == target, generation == token &+ 1, !wasContinuous || listenWhileVisible else { return }
        start(automatic: true, pending: pending, retries: retries)
    }

    private func cancelQuietApproval() {
        quietApproval?.cancel()
        quietApproval = nil
    }

    private func deliver(_ note: Instruction, text: String) {
        resetCapture()
        let finished = generation
        status = Status(heard: text, intent: note.intent, micAvailable: voice.isAvailable)
        guard current == note.target, generation == finished else { return }
        let event: Diagnostic
        switch note.intent {
        case .approve: event = .intentApprove
        case .stop: event = .intentStop
        case .why: event = .intentWhy
        case .rule: event = .intentRule
        case .edit: event = .intentEdit
        case .save: event = .intentSave
        case .name: event = .intentName
        }
        onDiagnostic?(event)
        guard current == note.target, generation == finished else { return }
        onInstruction?(note)
    }

    /// Key-up can finish only a capture initiated by that key. The automatic mic
    /// stays open through the full pause even if a key happens to be released.
    public func release() {
        guard !automatic else { return }
        finishCapture()
    }

    private func finishCapture() {
        guard state == .listening, finalDeadline == nil else { return }
        let token = generation
        finalDeadline = .now + .seconds(3)
        if automatic { onDiagnostic?(.waitingForFinal) }
        // A provider can finish synchronously. Keep the indicator until the mic is off.
        voice.end()
        guard generation == token else { return }
        expire(after: .seconds(3))
        status = Status(state: .finishing, heard: status.heard, micAvailable: true)
    }

    public func cancel() {
        if automatic && state == .listening { onDiagnostic?(.automaticStopped) }
        resetCapture()
        status = Status(micAvailable: voice.isAvailable)
    }

    private func askForAccess(for target: ReviewTarget) {
        let token = generation
        onDiagnostic?(.requestingAccess)
        voice.askForAccess { [weak self] in
            guard let self, self.state == .idle, self.generation == token, self.current == target else { return }
            let available = self.voice.isAvailable
            let reason: Diagnostic = available ? .accessGranted : self.voice.unavailableReason
            self.onDiagnostic?(reason)
            self.status = Status(micAvailable: available)
            guard self.generation == token, available || reason == .recognizerUnavailable else { return }
            self.retryWhenVisible(target, attempt: 0)
        }
    }

    /// Recheck consent, exact prompt and foreground window after every delay.
    /// A fast failing stream backs off to one attempt per four seconds, never a busy loop.
    private func renewSilentStream(_ target: ReviewTarget, count: Int) {
        let delay = Duration.milliseconds(250 << min(count, 4))
        let token = generation
        automatic = true
        timeout = Task { [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, let self, self.generation == token, self.current == target,
                  self.listenWhileVisible, self.listenAfterOffers, self.onStatus != nil else { return }
            guard self.canResumeListening() else { self.onDiagnostic?(.inactiveWindow); return }
            self.onDiagnostic?(.restartingSilentStream)
            self.start(automatic: true, silentEnds: min(count + 1, 4))
        }
    }

    /// The system permission sheet may briefly take focus. Never start on its reply alone.
    /// Only a still-open Numbers prompt with a fresh host focus check may recover.
    private func retryWhenVisible(_ target: ReviewTarget, attempt: Int) {
        guard case .table = target, listenWhileVisible, listenAfterOffers, current == target,
              onStatus != nil, attempt < 2 else { return }
        let token = generation
        timeout?.cancel()
        automatic = true
        timeout = Task { [weak self, sleep] in
            do { try await sleep(.milliseconds(attempt == 0 ? 400 : 1000)) } catch { return }
            guard !Task.isCancelled, let self, self.generation == token, self.current == target,
                  self.listenWhileVisible, self.listenAfterOffers, self.onStatus != nil else { return }
            guard self.canResumeListening() else { self.onDiagnostic?(.inactiveWindow); return }
            self.onDiagnostic?(.retrying)
            self.start(automatic: true, retries: attempt + 1)
        }
    }

    private func unavailable() {
        resetCapture()
        status = Status(state: .unavailable, micAvailable: voice.isAvailable)
    }

    private func resetCapture() {
        cancelQuietApproval()
        waitingForModel = nil
        modelChangedDuringCapture = false
        automatic = false
        listenDeadline = nil
        finalDeadline = nil
        generation &+= 1
        timeout?.cancel()
        timeout = nil
        voice.onPreview = nil
        voice.cancel()
    }

    private func expire(after delay: Duration) {
        timeout?.cancel()
        let token = generation
        timeout = Task { [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, let self, self.generation == token else { return }
            if !self.automatic { self.unavailable() }
            else if self.state == .listening {
                // The time limit may have cut off "yes, but …". Allow a final edit only.
                self.utterance.interrupted = true
                self.finishCapture()
            } else { self.cancel() }
        }
    }
}
