import Foundation
import PipCore

/// What the pill's voice line shows for an answer PipCore understood (the words themselves are never logged).
enum Understood {
    /// A plain yes approves, a plain no declines; a change is "narrow" when it drops items, else more info.
    static func face(_ intent: Instruction.Intent) -> (VoiceFace.Intent, String?)? {
        switch intent {
        case .approve: return (.approve, "Yes")
        case .stop: return (.decline, "Not now")
        case .why: return nil
        case .rule(let text, let scope): return (.narrow, "New rule: " + text + (scope == .everywhere ? " everywhere" : ""))
        case .save: return (.addInfo, "Save")
        case .name(let name): return (.addInfo, "Save as " + name)
        case .edit(let text):
            let line = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!, "))
            let lower = line.lowercased()
            let narrows = lower.hasPrefix("only ") || lower.hasPrefix("skip ") || AmountLimit(phrase: line) != nil
            return (narrows ? .narrow : .addInfo, line.prefix(1).uppercased() + line.dropFirst())
        }
    }

    /// The pill's mic part from PipCore's status. nil: no mic spot at all (no access, or listening off).
    static func voice(_ status: OfferInput.Status, _ understood: (VoiceFace.Intent, String?)?) -> VoiceFace? {
        guard status.micAvailable || status.state != .idle else { return nil }
        var face = VoiceFace(listening: status.listening, level: status.level, listenEndsAt: status.listenEndsAt,
                             heard: status.heard, heardFinal: status.heardFinal, micAvailable: status.micAvailable)
        if let understood, !status.listening {
            face.intent = understood.0
            face.intentSummary = understood.1
        } else if status.state == .unavailable {
            face.intent = .unclear       // heard nothing usable: the keys still work
        }
        return face
    }
}

/// Voice for the reminder offer (the pill machine's offer from the feed). The mic opens by itself for
/// a few seconds when a new offer appears ("Listen after offers"), and while the talk key is held.
/// PipCore's `PillDriver.respond` answers: a plain yes sends the yes key's own event for that exact
/// offer, a no dismisses it, a change goes to the backend. The demo offer (`--demo-offer`) has no feed
/// review, so it has no mic.
@MainActor
final class MailVoice {
    let input: OfferInput
    /// The mic part changed: draw the pill again.
    var onChange: () -> Void = {}
    /// PipCore's answer for the words (`PillDriver.respond`). nil: no feed to answer.
    var respond: (Instruction) async -> SteeringReply? = { _ in nil }
    /// "Why?": open the why lines, like the why key.
    var onWhy: () -> Void = {}

    private(set) var face: VoiceFace?
    private var target: ReviewTarget?
    private var understood: (VoiceFace.Intent, String?)?
    /// The offer that already had its listening window. A new revision of it does not open the mic again.
    private var cuedOffer: String?

    init(input: OfferInput) {
        self.input = input
        input.onStatus = { [weak self] status in self?.heard(status) }
        input.onInstruction = { [weak self] note in self?.instructed(note) }
    }

    var micAvailable: Bool { face?.micAvailable == true }
    /// The talk key is held: the wave-off key then forgets the words instead.
    var isTalking: Bool { face?.listening == true && face?.listenEndsAt == nil }

    /// After every machine change: the offer on the pill that voice may answer, or nil.
    func show(_ shown: ReviewTarget?) {
        guard shown != target else { return }
        target = shown
        understood = nil
        var cue: OfferCue?
        if case .mail(_, let offer, _, _, _, _) = shown, offer != cuedOffer {
            cuedOffer = offer
            cue = .followUp
        }
        input.show(shown, cue: cue)
        heard(input.status)
    }

    func talk(_ event: TalkEvent) {
        guard target != nil else { return }
        switch event {
        case .press: input.press()
        case .release: input.release()
        case .cancel: input.cancel()
        }
    }

    private func heard(_ status: OfferInput.Status) {
        if status.listening { understood = nil }
        let next = target == nil ? nil : Understood.voice(status, understood)
        guard next != face else { return }
        face = next
        onChange()
    }

    private func instructed(_ note: Instruction) {
        guard let said = target, note.target == said else { return }
        understood = Understood.face(note.intent)
        heard(input.status)
        Task {
            let reply = await self.respond(note)
            guard self.target == said else { return }     // approved, dismissed or replaced: the pill moved on
            switch reply {
            case .explanation?:
                self.understood = nil
                self.onWhy()
            case .approve?, .stopped?, .pending?, .review?:
                break
            case .stale?, .unavailable?, nil:
                self.understood = (.unclear, nil)
            }
            self.heard(self.input.status)
        }
    }
}
