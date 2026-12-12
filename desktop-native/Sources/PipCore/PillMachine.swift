import Foundation

/// One offer the native pill can act on: a follow-up with a concrete day.
public struct PillOffer: Equatable, Sendable {
    public var offerID: String
    public var revision: Int
    public var proposalID: String
    public var caseID: String
    public var routineName: String
    /// The pill's one line, without the brain's key hint.
    public var line: String
    public var why: String
    public var source: String
    public var due: DayDate
    /// The brain is not sure (kind "unsure") or the routine wants a person to confirm.
    public var isQuestion: Bool
    /// Injected by `--demo-offer`, never by the watcher. Marked in the pill and in History.
    public var isDemo: Bool

    public init(offerID: String, revision: Int, proposalID: String, caseID: String, routineName: String = "",
                line: String, why: String = "", source: String = "", due: DayDate,
                isQuestion: Bool = false, isDemo: Bool = false) {
        self.offerID = offerID
        self.revision = revision
        self.proposalID = proposalID
        self.caseID = caseID
        self.routineName = routineName
        self.line = line
        self.why = why
        self.source = source
        self.due = due
        self.isQuestion = isQuestion
        self.isDemo = isDemo
    }

    /// nil when the offer is not something Pip can do natively yet: no proposal id, no pill
    /// text, or no strict follow-up day (for example a reminder draft). Pip does not invent one.
    public init?(feed offer: FeedOffer) {
        let p = offer.proposal
        let line = PillText.stripKeyHint(p.pillText)
        guard !offer.offerID.isEmpty, offer.revision > 0, !p.proposalID.isEmpty,
              !p.caseID.isEmpty, !line.isEmpty, p.kind == "offer", p.decision == "offer",
              p.actionType.isEmpty || p.actionType == "schedule_followup",
              p.workflowID.isEmpty || p.workflowID == "invoice-follow-up",
              !p.requiresSendConfirmation, p.ghostFields.count == 1, let due = p.followUpDate else { return nil }
        self.init(offerID: offer.offerID, revision: offer.revision, proposalID: p.proposalID, caseID: p.caseID,
                  routineName: p.routineName, line: PillText.oneLine(line, limit: 60),
                  why: PillText.oneLine(p.why), source: PillText.oneLine(p.sourceSummary, limit: 80), due: due)
    }

    /// The sample offer for `--demo-offer`. Its day is computed, its text says it is a demo.
    public static func demo(today: DayDate = DayDate(date: Date()), serial: Int = 1) -> PillOffer {
        let due = today.nextWorkday
        return PillOffer(offerID: "demo-offer-\(serial)", revision: 0, proposalID: "demo-proposal-\(serial)",
                         caseID: "INV-204", routineName: "Invoice follow-up", line: "Follow up \(due.label)?",
                         why: "Demo offer. No mail was read for this one.",
                         source: "Started with --demo-offer", due: due, isDemo: true)
    }

    /// The watcher's fallback id ("desktop-<hash>") names a window, not a case. It is never shown.
    public var realCaseID: String? {
        caseID.isEmpty || caseID.hasPrefix("desktop-") ? nil : caseID
    }
}

/// Three short lines above the pill: what, the reason, the source.
public struct WhyCard: Equatable, Sendable {
    public var what: String
    public var reason: String
    public var source: String

    public init(what: String, reason: String, source: String) {
        self.what = what
        self.reason = reason
        self.source = source
    }
}

public extension TableBatch {
    init(table: any TableWriter, source: any TableReader, key: String,
         limit: @escaping @Sendable () -> AmountLimit? = { nil }, diagnostics: TableDecision.Sink? = nil) {
        self.init(table: table, source: source, key: key, limit: limit, trace: diagnostics ?? Self.consoleTrace(),
                  today: { DayDate(date: Date()).iso })
    }

    /// Local diagnostics also work without any Langfuse credentials.
    private static func consoleTrace() -> TableDecision.Sink? {
        guard ProcessInfo.processInfo.environment["ETC_TRACE_TABLES"] == "1" else { return nil }
        let session = UUID().uuidString
        return { decision in
            let ms = Int(Date().timeIntervalSince1970 * 1000)
            guard let data = try? JSONEncoder().encode(decision) else { return }
            print("etc.table \(session) \(ms) \(String(decoding: data, as: UTF8.self))")
        }
    }
}

public extension TableRun {
    var face: PillFace {
        let n = preview.rows.count
        let count = "\(n) row" + (n == 1 ? "" : "s")
        let canUndo: PillFace.Accessory = preview.verifiedCount > 0 ? .undo : .none
        func face(_ text: String, _ mood: PillFace.Mood, _ accessory: PillFace.Accessory,
                  _ why: WhyCard? = nil) -> PillFace {
            PillFace(text: text, accessory: accessory, mood: mood, demo: false, why: why,
                     numbers: preview, clickAccepts: phase == .review && !needsClarification)
        }
        switch phase {
        case .review:
            if needsClarification { return face("Which rows or date should I use?", .question, .none) }
            let why = WhyCard(what: "Fill \(count) in \(preview.destination)",
                              reason: "You just logged \(example) this way.",
                              source: preview.leftOutLine ?? preview.verifiedRunCount.map { "Learned from \($0) verified runs" } ?? "")
            return face(n == 1 ? "Same for the last one?" : "Same for the other \(n)?", .offer, .key(yes: true), why)
        case .working(let i):
            return face("Row \(i) of \(n)", .working, .progress(step: preview.verifiedCount, of: n))
        case .done:
            let elapsed = preview.elapsedMS.map { String(format: " · %.1f s", Double($0) / 1000) } ?? ""
            return face("\(count) filled" + elapsed, .done, canUndo)
        case .failed(let i):
            return face("Stopped at row \(i). Couldn’t verify.", .leaving, canUndo)
        case .stopped:
            return face("Stopped after \(preview.verifiedCount) of \(n)", .leaving, canUndo)
        case .dismissed:
            return face("OK, won't ask for these today.", .leaving, .none)
        }
    }
}

/// A read-only view of the existing review. No copy of the batch state or write token.
public struct RoutineFace: Equatable, Sendable {
    public typealias Item = TablePreview.Row
    public typealias ItemState = Item.State
    fileprivate let preview: TablePreview
    public var items: [Item] { preview.rows }
    public var destination: String { preview.destination }
    public var destinationDetail: String { items.map(\.range).joined(separator: ", ") }
    public var remainingCount: Int { preview.remainingCount }
    public var verifiedCount: Int { preview.verifiedCount }
    public var verifiedRunCount: Int? { preview.verifiedRunCount }
    public var elapsedMS: Int? { preview.elapsedMS }
    public var learnedFrom: [String] { preview.learnedFrom }
}

public extension TablePreview.Row {
    var detail: String { (values + [range]).joined(separator: " · ") }
}

/// What the pill shows right now. The view draws this and nothing else.
public struct PillFace: Equatable, Sendable {
    public enum Accessory: Equatable, Sendable {
        case none
        /// The yes-key chip. `yes: true` adds the word "yes" (a question).
        case key(yes: Bool)
        case progress(step: Int, of: Int)
        case undo
    }
    /// How the dog looks next to this pill.
    public enum Mood: Equatable, Sendable {
        case offer, question, working, done
        /// Stepping back: undone, waved off, or something failed.
        case leaving
    }
    public var text: String
    public var accessory: Accessory
    public var mood: Mood
    public var demo: Bool
    public var why: WhyCard?
    public var numbers: TablePreview? = nil
    public var routine: RoutineFace? { numbers.map(RoutineFace.init) }
    /// A click on the pill means yes.
    public var clickAccepts: Bool

    /// Once the write is complete the receipt and Undo take over.
    public var canStop: Bool {
        guard case .progress(let step, let total) = accessory else { return false }
        if let numbers { return numbers.remainingCount > 0 }
        return step < total
    }

    public init(text: String, accessory: Accessory, mood: Mood, demo: Bool, why: WhyCard? = nil,
                numbers: TablePreview? = nil, clickAccepts: Bool = false) {
        self.text = text
        self.accessory = accessory
        self.mood = mood
        self.demo = demo
        self.why = why
        self.numbers = numbers
        self.clickAccepts = clickAccepts
    }
}

public enum SaveResult: Equatable, Sendable {
    case saved
    /// An earlier yes already saved this follow-up; no second reminder was made.
    case alreadySaved
    case failed(String)
}

public enum UndoResult: Equatable, Sendable {
    case removed
    case alreadyGone
    /// The reminder was edited by hand since Pip saved it. It stays.
    case refused
    case failed(String)
}

/// The pill's state machine. Pure: events in, effects out, no clocks, no I/O.
public struct PillMachine: Sendable {
    public enum Phase: Equatable, Sendable {
        case watching                        // nothing on screen
        case offer(PillOffer)                // also the question state (offer.isQuestion)
        case working(PillOffer, step: Int)   // 1 ask the feed, 2 save, 3 read back
        case undoing(PillOffer)
        case done(String, undo: PillOffer?)
        case failed(String)
        case warn(String)                    // mistake-catcher: reserved, nothing produces it yet
    }

    public enum Event: Equatable, Sendable {
        case feed(FeedSnapshot?)             // nil: no usable feed (down, closed, paused)
        case demo(PillOffer)
        case accept                          // the yes key or a click on the pill
        case waveOff                         // the wave-off key or the × button
        case toggleWhy                       // the why key
        case hover(Bool)
        case feedAnswered(offerID: String, FeedAnswer)
        case progress(offerID: String, step: Int)
        case saved(offerID: String, SaveResult)
        case undo
        case undone(UndoResult)
        case timer(Int)
    }

    public enum Effect: Equatable, Sendable {
        case act(FeedAction, PillOffer)
        case save(PillOffer)
        case undo(PillOffer)
        case timer(token: Int, seconds: Double)
    }

    public static let stepCount = 3
    /// Undo stays on the pill this long; afterwards it lives in History and the menu-bar menu.
    public static let doneSeconds = 30.0
    public static let failedSeconds = 5.0
    public static let shortSeconds = 3.0
    /// Pip's own key press counts as typing for the watcher, which parks the offer for a moment.
    public static let ownKeyGraceSeconds = 1.5

    public private(set) var phase: Phase = .watching
    public private(set) var whyPinned = false
    public private(set) var hovering = false
    public private(set) var latest: FeedSnapshot?

    private var answered: [String] = []      // offer ids already answered; never shown again
    private var ownKeyGrace = false
    private var token = 0

    public init() {}

    // MARK: Derived

    public var isVisible: Bool { phase != .watching }

    /// A working offer still accepts the wave-off key as Stop.
    public var keysActive: Bool {
        if case .offer = phase { return true }
        return face?.canStop == true
    }

    public var face: PillFace? {
        switch phase {
        case .watching:
            return nil
        case .offer(let o):
            let why = (whyPinned || hovering) ? WhyCard(
                what: "Follow-up: \(o.due.longLabel)" + (o.realCaseID.map { " · \($0)" } ?? ""),
                reason: o.why, source: o.source) : nil
            return PillFace(text: o.line, accessory: .key(yes: o.isQuestion),
                            mood: o.isQuestion ? .question : .offer, demo: o.isDemo, why: why, clickAccepts: true)
        case .working(let o, let step):
            return PillFace(text: "Step \(step) of \(Self.stepCount)",
                            accessory: .progress(step: step, of: Self.stepCount), mood: .working, demo: o.isDemo, why: nil,
                            clickAccepts: false)
        case .undoing(let o):
            return PillFace(text: "Taking it back", accessory: .none, mood: .working, demo: o.isDemo, why: nil,
                            clickAccepts: false)
        case .done(let text, let undo):
            return PillFace(text: text, accessory: undo == nil ? .none : .undo, mood: undo == nil ? .leaving : .done,
                            demo: undo?.isDemo ?? false, why: nil, clickAccepts: false)
        case .failed(let text), .warn(let text):
            return PillFace(text: text, accessory: .none, mood: .leaving, demo: false, why: nil, clickAccepts: false)
        }
    }

    // MARK: Events

    public mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .feed(let snapshot):
            latest = snapshot
            return applyFeed()

        case .demo(let offer):
            guard phase == .watching, !answered.contains(offer.offerID) else { return [] }
            show(offer)
            return []

        case .accept:
            guard case .offer(let o) = phase else { return [] }   // a second press does nothing
            remember(o.offerID)
            resetWhy()
            phase = .working(o, step: 1)
            return [.act(.accept, o)]

        case .waveOff:
            switch phase {
            case .offer(let o):
                remember(o.offerID)
                return [.act(.dismiss, o)] + settle()
            case .done, .failed, .warn:
                return settle()
            case .watching, .working, .undoing:
                return []
            }

        case .toggleWhy:
            guard case .offer = phase else { return [] }
            whyPinned.toggle()
            ownKeyGrace = true
            return [startTimer(Self.ownKeyGraceSeconds)]

        case .hover(let inside):
            guard hovering != inside else { return [] }
            hovering = inside
            switch phase {
            case .done, .failed, .warn:
                // Do not take the Undo button away from under the pointer.
                if inside { token += 1; return [] }
                return [startTimer(Self.shortSeconds)]
            default:
                return []
            }

        case .feedAnswered(let id, let answer):
            guard case .working(let o, 1) = phase, o.offerID == id else { return [] }
            if answer == .stale { return fail("That offer ended. Nothing was saved.") }
            guard answer.authorizes(o) else {
                return fail("Etc. could not confirm the offer. Nothing was saved.")
            }
            phase = .working(o, step: 2)
            return [.save(o)]

        case .progress(let id, let step):
            guard case .working(let o, let now) = phase, o.offerID == id, now >= 2, step > now,
                  step <= Self.stepCount else { return [] }
            phase = .working(o, step: step)
            return []

        case .saved(let id, let result):
            guard case .working(let o, let step) = phase, o.offerID == id, step >= 2 else { return [] }
            switch result {
            case .saved:
                phase = .done("Done: follow-up \(o.due.label)", undo: o)
            case .alreadySaved:
                phase = .done("Already saved: follow-up \(o.due.label)", undo: o)
            case .failed(let message):
                return fail(message)
            }
            return [startTimer(Self.doneSeconds)]

        case .undo:
            guard case .done(_, let undo?) = phase else { return [] }
            token += 1
            phase = .undoing(undo)
            return [.undo(undo)]

        case .undone(let result):
            guard case .undoing = phase else { return [] }
            switch result {
            case .removed:
                phase = .done("Undone. The reminder is gone.", undo: nil)
            case .alreadyGone:
                phase = .done("It was already gone from Reminders.", undo: nil)
            case .refused:
                return fail("You changed it, so I left it.")
            case .failed(let message):
                return fail(message)
            }
            return [startTimer(Self.shortSeconds)]

        case .timer(let fired):
            guard fired == token else { return [] }   // an old timer
            switch phase {
            case .offer:
                ownKeyGrace = false
                return applyFeed()
            case .done, .failed, .warn:
                return settle()
            case .watching, .working, .undoing:
                return []
            }
        }
    }

    /// Park approval immediately. Replayed snapshots of the old offer stay hidden.
    mutating func retireForCorrection(_ id: String) {
        remember(id)
        if case .offer(let o) = phase, o.offerID == id { _ = settle() }
    }

    // MARK: Internals

    private func candidate() -> PillOffer? {
        guard let current = latest?.current, !answered.contains(current.offerID) else { return nil }
        return PillOffer(feed: current)
    }

    private mutating func applyFeed() -> [Effect] {
        switch phase {
        case .watching:
            if let next = candidate() { show(next) }
        case .offer(let shown):
            if let next = candidate() {
                if next.offerID != shown.offerID || next.revision != shown.revision { show(next) }
            } else if shown.isDemo {
                break   // the demo offer does not come from the feed, so the feed cannot end it
            } else if ownKeyGrace, latest?.parked.contains(where: {
                $0.offerID == shown.offerID && $0.revision == shown.revision }) == true {
                break   // parked by Pip's own key press; it comes back or the grace timer hides it
            } else {
                phase = .watching
                resetWhy()
            }
        case .working, .undoing, .done, .failed, .warn:
            break       // finish what the person started; the feed is looked at again afterwards
        }
        return []
    }

    private mutating func show(_ offer: PillOffer) {
        resetWhy()
        phase = .offer(offer)
    }

    private mutating func resetWhy() {
        whyPinned = false
        ownKeyGrace = false
        token += 1
    }

    private mutating func settle() -> [Effect] {
        phase = .watching
        hovering = false
        resetWhy()
        return applyFeed()
    }

    private mutating func fail(_ message: String) -> [Effect] {
        phase = .failed(message)
        return [startTimer(Self.failedSeconds)]
    }

    private mutating func startTimer(_ seconds: Double) -> Effect {
        token += 1
        return .timer(token: token, seconds: seconds)
    }

    private mutating func remember(_ offerID: String) {
        answered.append(offerID)
        if answered.count > 64 { answered.removeFirst(answered.count - 64) }
    }
}
