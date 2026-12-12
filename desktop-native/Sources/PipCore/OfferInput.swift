import Foundation

/// Speech output never accepts document text, names, amounts or a transcript.
public enum OfferCue: Equatable, Sendable {
    case followUp, rows(Int), reviewReady

    public var phrase: String {
        switch self {
        case .followUp: return "A follow-up is ready for review."
        case .rows(1): return "Same for the last one?"
        case .rows(let n) where (2...9).contains(n):
            return "Same for the other \(["two","three","four","five","six","seven","eight","nine"][n - 2])?"
        case .rows: return "More rows are ready for review."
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
        !confidences.contains { $0 > 0 && $0 < minimumConfidence }
    }
}

/// The end of what someone said during the automatic window, from the live level and text.
/// Speech is loud input or new words; the end is a quiet stretch after words. A plain yes or no
/// ends after `clear` of quiet, anything else after `unclear` (a pause inside "only the first … two").
struct UtteranceEnd {
    static let clear = Duration.milliseconds(600)
    static let unclear = Duration.milliseconds(1500)
    private var floor = Double.infinity
    private var lastActivity: ContinuousClock.Instant?
    private(set) var text = ""

    mutating func level(_ value: Double, at now: ContinuousClock.Instant) {
        guard value.isFinite else { return }
        floor = min(floor, max(value, 0.002))
        if value > max(0.02, floor * 4) { lastActivity = now }
    }

    mutating func partial(_ words: String, at now: ContinuousClock.Instant) {
        guard words != text else { return }
        text = words
        lastActivity = now
    }

    /// The quiet needed now: nil while nothing was said.
    func ended(at now: ContinuousClock.Instant, for target: ReviewTarget) -> Bool {
        guard let lastActivity, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        let intent = Instruction(text, for: target)?.intent
        let quiet = intent == .approve || intent == .stop ? Self.clear : Self.unclear
        return now - lastActivity >= quiet
    }
}

@MainActor public protocol LocalVoice: AnyObject {
    var isAvailable: Bool { get }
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
    var canAskForAccess: Bool { false }
    func askForAccess(_ done: @escaping @MainActor @Sendable () -> Void) {}
    var onPreview: (@MainActor @Sendable (VoicePreview) -> Void)? {
        get { nil }
        set {}
    }
}

/// A push-to-talk note requires release. The optional short window ends on a
/// final utterance or after five seconds, whichever comes first.
/// Call show(nil) on pause, leaving the task or closing a review.
@MainActor public final class OfferInput {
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
        didSet { if onStatus == nil && automatic { cancel() } }
    }
    public var listenAfterOffers = false {
        didSet { if !listenAfterOffers && automatic { cancel() } }
    }
    public var speakOffers = false {
        didSet { if oldValue && !speakOffers { cancel() } }
    }
    public var onInstruction: ((Instruction) -> Void)?
    private let voice: any LocalVoice
    private var current: ReviewTarget?
    private var lastPresented: ReviewTarget?
    private var automatic = false
    private var finalDeadline: ContinuousClock.Instant?
    private var generation: UInt64 = 0
    private var timeout: Task<Void, Never>?
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// The clock for the end of an utterance (tests move it by hand).
    var now: () -> ContinuousClock.Instant = { .now }
    private var utterance = UtteranceEnd()

    public init(voice: any LocalVoice) { self.voice = voice }

    isolated deinit {
        timeout?.cancel()
        voice.cancel()
    }

    /// Only provide a cue for a new, visible offer. Redraws, permission changes and
    /// corrections of the same review must never start another microphone session.
    public func show(_ target: ReviewTarget?, cue: OfferCue? = nil) {
        guard current != target else { return }
        current = target
        cancel()
        guard current == target, let target else { return }
        let fresh = lastPresented != target
        lastPresented = target
        guard let cue else { return }
        guard fresh, listenAfterOffers, onStatus != nil, voice.isAvailable else {
            // The first time listening is needed, macOS asks. This offer then shows the mic chip;
            // audio starts only on a later offer or a press, never on a permission reply.
            if fresh, listenAfterOffers, onStatus != nil, voice.canAskForAccess { askForAccess() }
            if speakOffers { voice.speak(cue) }
            return
        }
        if speakOffers {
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

    /// The host captures the target when editing starts. Cancel on the first keystroke.
    public func type(_ text: String, for target: ReviewTarget) {
        guard target == current else { return }
        resetCapture()
        let token = generation
        status = Status(micAvailable: voice.isAvailable)
        guard target == current, token == generation else { return }
        if let note = Instruction(text, for: target) { onInstruction?(note) }
    }

    public func press() { start(automatic: false) }

    private func start(automatic: Bool) {
        guard let target = current, state != .listening, state != .finishing else { return }
        if automatic && (!listenAfterOffers || onStatus == nil || !voice.isAvailable) { return }
        resetCapture()
        self.automatic = automatic
        let token = generation
        let seconds = automatic ? 5 : 12
        let deadline = ContinuousClock.now + .seconds(seconds)
        let indicator = Status(state: .listening,
                               listenEndsAt: automatic ? Date().addingTimeInterval(Double(seconds)) : nil,
                               micAvailable: true)
        // Publish the indicator first. Closing the review here must prevent capture.
        if automatic {
            status = indicator
            guard generation == token, state == .listening else { return }
        }
        utterance = UtteranceEnd()
        voice.onPreview = { [weak self] preview in
            guard let self, self.generation == token, self.current == target, self.state == .listening else { return }
            let now = self.now()
            switch preview {
            case .level(let value):
                self.status.level = value.isFinite ? min(1, max(0, value)) : 0
                self.utterance.level(value, at: now)
            case .partial(let text):
                guard text.unicodeScalars.count <= 280,
                      !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                else { self.status.heard = nil; return }
                self.status.heard = text
                self.utterance.partial(text, at: now)
            }
            // The automatic window ends as soon as the person stops talking; the final words then
            // act at once. A held talk key ends only when it is let go.
            guard self.automatic, self.generation == token, self.state == .listening,
                  self.utterance.ended(at: now, for: target) else { return }
            self.release()
        }
        let started = voice.begin { [weak self] text in
            guard let self, self.generation == token, self.current == target else { return }
            let valid = self.finalDeadline.map { ContinuousClock.now <= $0 }
                ?? (automatic && self.state == .listening && ContinuousClock.now <= deadline)
            guard valid, let text, let note = Instruction(text, for: target) else {
                if automatic { self.cancel() } else { self.unavailable() }
                return
            }
            self.resetCapture()
            let finished = self.generation
            self.status = Status(heard: text, intent: note.intent, micAvailable: self.voice.isAvailable)
            guard self.current == target, self.generation == finished else { return }
            self.onInstruction?(note)
        }
        guard generation == token else { return }
        guard started else { unavailable(); return }
        expire(after: .seconds(seconds))
        if !automatic { status = indicator }
    }

    public func release() {
        guard state == .listening, finalDeadline == nil else { return }
        let token = generation
        finalDeadline = .now + .seconds(3)
        // A provider can finish synchronously. Keep the indicator until the mic is off.
        voice.end()
        guard generation == token else { return }
        expire(after: .seconds(3))
        status = Status(state: .finishing, heard: status.heard, micAvailable: true)
    }

    public func cancel() {
        resetCapture()
        status = Status(micAvailable: voice.isAvailable)
    }

    private func askForAccess() {
        voice.askForAccess { [weak self] in
            guard let self, self.state == .idle else { return }
            self.status = Status(micAvailable: self.voice.isAvailable)
        }
    }

    private func unavailable() {
        resetCapture()
        status = Status(state: .unavailable, micAvailable: voice.isAvailable)
    }

    private func resetCapture() {
        automatic = false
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
            else if self.state == .listening { self.release() }
            else { self.cancel() }
        }
    }
}
