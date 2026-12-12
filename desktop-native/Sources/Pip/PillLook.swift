import PipCore
import SwiftUI

/// What the pill view draws: PipCore's `PillFace`, plus the Numbers rows and the Stop control.
///
/// PREVIEW: PipCore has no `PillFace.numbers` yet. Until it lands, `NumbersFace` below is a local
/// copy of that shape and only `--demo-numbers` fills it (NumbersDemo.swift). When PipCore has it,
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
    var numbers: NumbersFace?

    init(text: String, accessory: Accessory, dog: DogState, demo: Bool, why: WhyLook? = nil,
         clickAccepts: Bool = false, numbers: NumbersFace? = nil) {
        self.text = text
        self.accessory = accessory
        self.dog = dog
        self.demo = demo
        self.why = why
        self.clickAccepts = clickAccepts
        self.numbers = numbers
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
        numbers = nil   // PREVIEW: becomes `face.numbers` once PipCore carries it
    }

    /// The rows are a proposal: nothing is written yet, the card shows the exact cells and values.
    var proposes: Bool {
        if case .key = accessory { return true }
        return false
    }

    /// Rows are being written right now.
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

/// PREVIEW copy of the planned `PillFace.numbers`: where the rows go and how far each one is.
struct NumbersFace: Equatable {
    enum RowState: Equatable {
        case pending
        /// The values are in the table, but not read back yet.
        case written
        /// Read back and equal to what was proposed. Only these count as progress.
        case verified
        case failed
    }

    struct Row: Equatable, Identifiable {
        var caseID: String
        var label: String
        /// The cells of this row, e.g. "A6:D6".
        var range: String
        /// The proposed value per cell, in the order of the range.
        var values: [String]
        var state = RowState.pending

        var id: String { caseID + " " + range }
    }

    /// Document, table and cells, e.g. "Invoice log · Invoices · A6:D8".
    var destination: String
    var rows: [Row]
    var remainingCount: Int
    var learnedFrom: [String]
    var verifiedRunCount: Int?
    var verifiedCount: Int
    var elapsedMS: Int?
}
