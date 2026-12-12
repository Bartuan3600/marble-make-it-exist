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
        let effects = machine.handle(event)
        onChange?(before)
        effects.forEach(run)
    }

    private func run(_ effect: PillMachine.Effect) {
        switch effect {
        case .act(let action, let offer):
            if action == .accept { approvalTime = .now }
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
                                                   started: approvalTime) { step in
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
