import Foundation

/// Runs the pill machine's effects: the feed call, the reminder save, Undo and the timers.
/// The order is fixed here and tested: the yes goes to the feed first; a reminder is saved only
/// when the machine asks for it, which it does only after the feed took the yes.
@MainActor
public final class PillDriver {
    public typealias Act = @Sendable (FeedAction, PillOffer) async -> FeedAnswer

    public private(set) var machine = PillMachine()
    /// Called after every state change (the UI redraws) with the phase before it.
    public var onChange: ((PillMachine.Phase) -> Void)?
    /// Called when a receipt may have changed (History reloads).
    public var onReceipt: (() -> Void)?

    private let act: Act
    private let reminders: ActionService
    private let sleep: @Sendable (Double) async -> Void
    /// Each working step stays at least this long, so the pill does not flicker through them.
    private let stepHold: Double
    private var correcting: ReviewTarget?
    private var stopRequested = false
    private var approvalTime: ContinuousClock.Instant?

    public init(actions reminders: ActionService, stepHold: Double = 0.35,
                sleep: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
                act: @escaping Act) {
        self.reminders = reminders
        self.stepHold = stepHold
        self.sleep = sleep
        self.act = act
    }

    public func send(_ event: PillMachine.Event) {
        let before = machine.phase
        if case .waveOff = event, case .working(let offer, _) = before {
            stopSaving(offerID: offer.offerID, revision: offer.revision)
            return
        }
        // The first redraw may deliver Stop synchronously. A repeated yes must not reset it.
        if case .accept = event, case .offer = before {
            stopRequested = false
            approvalTime = .now
        }
        if case .feed(let snapshot) = event, let target = correcting, snapshot?.matches(target) != true {
            correcting = nil
        }
        let effects = machine.handle(event)
        onChange?(before)
        effects.forEach(run)
    }

    /// The UI can keep the Stop control bound to this token even during a pending note.
    public var pendingCorrection: ReviewTarget? { correcting }

    /// Stop during native save never claims the result up front. The receipt decides it.
    public func stopSaving(offerID: String, revision: Int) {
        guard case .working(let offer, _) = machine.phase, machine.face?.canStop == true,
              offer.offerID == offerID, offer.revision == revision else { return }
        stopRequested = true
    }

    public func respond(to instruction: Instruction, via client: FeedClient) async -> SteeringReply {
        let target = instruction.target
        guard case .mail(_, let id, let revision, _, _, _) = target,
              let feed = machine.latest, feed.matches(target) else { return .stale }
        let stopping = instruction.intent == .stop
        if let correcting {
            guard stopping, correcting == target else { return .stale }
        } else {
            guard let item = feed.current else { return .stale }
            if case .offer(let shown) = machine.phase {
                guard shown.offerID == id, shown.revision == revision else { return .stale }
            } else if machine.phase != .watching || item.proposal.kind != "question" { return .stale }
        }
        let text: String?
        switch instruction.intent {
        case .why: return .explanation(feed.current?.proposal.why ?? "")
        case .approve:
            guard case .offer(let shown) = machine.phase, shown.offerID == id, shown.revision == revision,
                  !shown.isDemo else { return .stale }
            // Legacy feeds can still show a day for manual review. Speech needs the explicit
            // action, the real Reminder adapter and the same displayed values, even if an ID
            // was reused. The feed must still accept this exact revision before any save.
            guard reminders.supportsSpokenReminder, feed.pending == nil, let item = feed.current,
                  item.expiresInS > 0, item.proposal.workflowID == "invoice-follow-up",
                  item.proposal.actionType == "schedule_followup", PillOffer(feed: item) == shown
            else { return .unavailable }
            send(.accept)
            return .approve
        case .rule, .save, .name: return .unavailable
        case .stop: text = nil
        case .edit(let line):
            guard !line.contains("?") else { return .unavailable }
            text = line
        }
        let before = machine.phase
        machine.retireForCorrection(id)
        correcting = stopping ? nil : target
        onChange?(before)
        let reply = await client.steer(text, id: id, revision: revision)
        guard machine.latest?.matches(target) == true, stopping || correcting == target else { return .stale }
        if reply != .pending { correcting = nil }
        return reply
    }

    private func run(_ effect: PillMachine.Effect) {
        switch effect {
        case .act(let action, let offer):
            Task {
                // A demo offer does not exist in the feed, so there is nothing to tell the feed.
                async let hold: Void = sleep(action == .accept ? stepHold : 0)
                let answer = offer.isDemo ? FeedAnswer.recorded : await act(action, offer)
                await hold
                guard action == .accept else { return }   // a wave-off needs no follow-up
                send(.feedAnswered(offerID: offer.offerID, answer))
            }
        case .save(let offer):
            Task {
                let hold = stepHold
                let started = Date()
                let outcome = await reminders.save(offer: offer, forwarded: !offer.isDemo,
                                                   started: approvalTime, stopped: { await self.stopRequested }) { step in
                    await self.sleep(max(0, hold - Date().timeIntervalSince(started)))
                    await self.send(.progress(offerID: offer.offerID, step: step))
                    await self.sleep(hold)
                }
                approvalTime = nil
                onReceipt?()
                send(.saved(offerID: offer.offerID, outcome.result))
            }
        case .undo(let offer):
            Task {
                let result = await reminders.undo(proposalID: offer.proposalID)
                onReceipt?()
                send(.undone(result))
            }
        case .timer(let token, let seconds):
            Task {
                await sleep(seconds)
                send(.timer(token))
            }
        }
    }
}
