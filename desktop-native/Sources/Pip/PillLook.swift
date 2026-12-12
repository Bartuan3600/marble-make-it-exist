import PipCore
import SwiftUI

/// What the pill view draws: PipCore's `PillFace`, plus the routine card, the Stop control and the mic.
///
/// PREVIEW: PipCore has no `PillFace.routine` and no voice fields yet. Until they land, `RoutineFace`
/// and `VoiceFace` below are local copies of those shapes and only the demo flags fill them
/// (RoutineDemo.swift). When PipCore has them, map them in `init(_ face:)` and delete what is
/// marked PREVIEW. The views do not change.
struct PillLook: Equatable {
    enum Accessory: Equatable {
        case none
        /// The yes-key chip. `yes: true` adds the word "yes" (a question).
        case key(yes: Bool)
        /// `step` of `of` are finished. `stop`: the person can stop the run from the pill.
        case progress(step: Int, of: Int, stop: Bool)
        case undo
    }

    var text: String
    var accessory: Accessory
    var dog: DogState
    var demo: Bool
    var why: WhyLook?
    /// A click on the pill means yes.
    var clickAccepts: Bool
    var routine: RoutineFace?
    /// The microphone and what was heard. nil: this pill has nothing to do with voice.
    var voice: VoiceFace?

    init(text: String, accessory: Accessory, dog: DogState, demo: Bool, why: WhyLook? = nil,
         clickAccepts: Bool = false, routine: RoutineFace? = nil, voice: VoiceFace? = nil) {
        self.text = text
        self.accessory = accessory
        self.dog = dog
        self.demo = demo
        self.why = why
        self.clickAccepts = clickAccepts
        self.routine = routine
        self.voice = voice
    }

    init(_ face: PillFace) {
        switch face.accessory {
        case .none: accessory = .none
        case .key(let yes): accessory = .key(yes: yes)
        case .progress(let step, let of): accessory = .progress(step: step, of: of, stop: false)
        case .undo: accessory = .undo
        }
        text = face.text
        dog = DogState(face.mood)
        demo = face.demo
        why = face.why.map { WhyLook(what: $0.what, reason: $0.reason, source: $0.source) }
        clickAccepts = face.clickAccepts
        routine = nil   // PREVIEW: becomes `face.routine` once PipCore carries it
        voice = nil     // PREVIEW: becomes the voice fields of `face` once PipCore carries them
    }

    /// The items are a proposal: nothing is written yet.
    var proposes: Bool {
        if case .key = accessory { return true }
        return false
    }

    /// The card says what Eti will touch: where, and the items' names. With one item the pill
    /// says it all, so the card stays away until the why lines are open (they open inside it).
    var card: RoutineFace? {
        guard let routine, routine.items.count >= 2 || why != nil || valuesChanged else { return nil }
        return routine
    }

    /// The person just added something by voice ("make it Tuesday"): the card shows the exact
    /// values, so what changed can be read before Eti goes on.
    var valuesChanged: Bool { voice?.intent == .addInfo }

    // MARK: Voice: what the one line says, and what the mic spot shows

    /// Whose words the pill's one line holds right now.
    enum Line: Equatable {
        /// Eti's own line: the offer, a result, or what it understood.
        case eti(String)
        /// The person's words as heard so far. Quiet, in quotes, cut at the front when long.
        case person(String)
    }

    var line: Line {
        guard let voice else { return .eti(text) }
        if let intent = voice.intent {
            let summary = voice.intentSummary ?? ""
            return .eti(summary.isEmpty ? (intent == .unclear ? VoiceFace.unclearLine : text) : summary)
        }
        if let heard = voice.heard, !heard.isEmpty { return .person(heard) }
        return .eti(text)
    }

    /// The one spot on the pill that belongs to the microphone.
    enum Mic: Equatable {
        /// No mic, or nothing to say right now: the spot is not there and the pill looks as it did before voice.
        case none
        /// The mic is on. `endsAt` nil: it stays on for as long as the talk key or the chip is held.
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

    /// Eti understood an answer and goes on by itself: the yes key is no longer a question.
    var answered: Bool {
        switch voice?.intent {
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

/// PREVIEW copy of the planned `PillFace.routine`: where a routine's work goes and how far each
/// item is. The same shape for every routine: rows in Numbers, reminders, calendar events, mail drafts.
struct RoutineFace: Equatable {
    enum ItemState: Equatable {
        case pending
        /// It is in the app, but not read back yet.
        case written
        /// Read back and equal to what was proposed. Only these count as progress.
        case verified
        case failed
    }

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

/// PREVIEW copy of the planned voice fields of `PillFace`: is the microphone on, how loud is it,
/// what was heard, and what Eti made of it. The backend fills these; the views only draw them.
///
/// When an offer appears Eti listens by itself for a few seconds (`listening`, `listenEndsAt`).
/// Words arrive in `heard` while they are spoken; `heardFinal` closes them; then `intent` and
/// `intentSummary` say what Eti understood ("Yes, all 3", "Only INV-205, INV-206", "Tuesday instead").
/// Narrowing changes `RoutineFace.items`, added info changes their `detail`.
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

/// "Listen after offers" in Settings and in the menu-bar menu. Off: the microphone is never
/// opened and the pill has no mic chip (`micAvailable` false). UI only for now: the demo reads it.
enum VoiceSetting {
    static let listenAfterOffersKey = "listenAfterOffers"
    /// PREVIEW: no real microphone is connected yet, and Settings says so. Set to false (or delete)
    /// when the backend listens for real.
    static let previewOnly = true
}
