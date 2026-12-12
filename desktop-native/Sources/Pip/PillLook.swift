import PipCore
import SwiftUI

/// What the pill view draws: PipCore's `PillFace`, plus the routine card and the Stop control.
///
/// PREVIEW: PipCore has no `PillFace.routine` yet. Until it lands, `RoutineFace` below is a local
/// copy of that shape and only the demo flags fill it (RoutineDemo.swift). When PipCore has it,
/// map it in `init(_ face:)` and delete what is marked PREVIEW. The views do not change.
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

    init(text: String, accessory: Accessory, dog: DogState, demo: Bool, why: WhyLook? = nil,
         clickAccepts: Bool = false, routine: RoutineFace? = nil) {
        self.text = text
        self.accessory = accessory
        self.dog = dog
        self.demo = demo
        self.why = why
        self.clickAccepts = clickAccepts
        self.routine = routine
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
    }

    /// The items are a proposal: nothing is written yet.
    var proposes: Bool {
        if case .key = accessory { return true }
        return false
    }

    /// The card says what Eti will touch: where, and the items' names. With one item the pill
    /// says it all, so the card stays away until the why lines are open (they open inside it).
    var card: RoutineFace? {
        guard let routine, routine.items.count >= 2 || why != nil else { return nil }
        return routine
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
