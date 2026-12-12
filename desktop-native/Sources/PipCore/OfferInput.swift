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

@MainActor public protocol LocalVoice: AnyObject {
    func speak(_ cue: OfferCue)
    /// Return false if permission or strictly local recognition is unavailable.
    func begin(_ result: @escaping @MainActor (String?) -> Void) -> Bool
    func end()
    func cancel()
}

/// View-independent input lifetime. A recording only becomes a note after release.
/// Call show(nil) on pause, leaving the task or closing a review.
@MainActor public final class OfferInput {
    public enum State: Equatable { case idle, listening, finishing, unavailable }
    public private(set) var state = State.idle
    public var speakOffers = false {
        didSet { if !speakOffers { cancel() } }
    }
    public var onInstruction: ((Instruction) -> Void)?
    private let voice: any LocalVoice
    private var current: ReviewTarget?
    private var generation: UInt64 = 0
    private var timeout: Task<Void, Never>?

    public init(voice: any LocalVoice) { self.voice = voice }

    public func show(_ target: ReviewTarget?, cue: OfferCue? = nil) {
        guard current != target else { return }
        cancel()
        current = target
        if target != nil, speakOffers, let cue { voice.speak(cue) }
    }

    /// The host captures the target when editing starts. Cancel on the first keystroke.
    public func type(_ text: String, for target: ReviewTarget) {
        guard target == current else { return }
        cancel()
        if let note = Instruction(text, for: target) { onInstruction?(note) }
    }

    public func press() {
        guard let target = current, state != .listening, state != .finishing else { return }
        cancel()
        let token = generation
        state = .listening
        let started = voice.begin { [weak self] text in
            guard let self, self.generation == token, self.current == target else { return }
            guard self.state == .finishing, let text, let note = Instruction(text, for: target) else {
                self.cancel()
                self.state = .unavailable
                return
            }
            self.cancel()
            self.onInstruction?(note)
        }
        guard started else { cancel(); state = .unavailable; return }
        if state == .listening { expire(after: .seconds(12)) }
    }

    public func release() {
        guard state == .listening else { return }
        state = .finishing
        expire(after: .seconds(3))
        voice.end()
    }

    public func cancel() {
        generation &+= 1
        timeout?.cancel()
        timeout = nil
        state = .idle
        voice.cancel()
    }

    private func expire(after delay: Duration) {
        timeout?.cancel()
        let token = generation
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.generation == token else { return }
            self.cancel()
            self.state = .unavailable
        }
    }
}
