import Foundation

public enum ActionAccess: Equatable, Sendable {
    case notAsked, allowed, denied
}

public struct StoredItem: Equatable, Sendable {
    public var id: String
    public var snapshot: ItemSnapshot
    public var createdAt: Date?

    public init(id: String, snapshot: ItemSnapshot, createdAt: Date? = nil) {
        self.id = id
        self.snapshot = snapshot
        self.createdAt = createdAt
    }
}

/// One thing Pip can do in another app after a yes. Reminders is the first; a Calendar event,
/// a Mail draft or a Numbers row plug in here later without touching the rules.
///
/// A target only knows its app: where things go, how to create one item, how to read it back,
/// how to delete it. The rules (once per proposal, verify before Done, Undo only if unchanged,
/// one receipt per proposal) live in ActionService and are the same for every target.
public protocol ActionTarget: Sendable {
    /// Stored in the receipt: "reminder".
    var kind: String { get }
    /// Words for the pill and History, e.g. "Reminders".
    var appName: String { get }

    func access() -> ActionAccess
    /// Asks macOS (the system shows its own prompt). Returns the access afterwards.
    func requestAccess() async -> ActionAccess
    /// Where a new item goes (the default Reminders list). nil: there is no such place.
    func place() -> (id: String, name: String)?
    /// The exact values to save for this offer, built by code from the offer's ids and day.
    /// nil: this target cannot do this offer.
    func snapshot(for offer: PillOffer, placeID: String) -> ItemSnapshot?
    /// One line for History.
    func summary(for offer: PillOffer) -> String
    /// Saves exactly one item with these values and returns its identifier.
    func create(_ snapshot: ItemSnapshot) throws -> String
    /// A fresh read by identifier. nil: no such item.
    func read(id: String) -> StoredItem?
    /// Recheck the item in the store immediately before removing it.
    func delete(id: String, matching snapshot: ItemSnapshot) throws
}

public enum SaveOutcome: Equatable, Sendable {
    case saved(Receipt)
    /// Nothing new was created: an earlier yes already saved this.
    case alreadySaved(Receipt)
    case failed(String)

    public var result: SaveResult {
        switch self {
        case .saved: return .saved
        case .alreadySaved: return .alreadySaved
        case .failed(let message): return .failed(message)
        }
    }
}

public enum ActionMessage {
    public static func accessOff(_ app: String) -> String { "\(app) access is off. Nothing was saved." }
    public static func noPlace(_ app: String) -> String { "\(app) has no default list. Nothing was saved." }
    public static func notSaved(_ app: String) -> String { "\(app) did not take it. Nothing was saved." }
    public static func notVerified(_ app: String) -> String { "Etc. could not check it. Look in \(app)." }
    public static func notDeleted(_ app: String) -> String { "\(app) did not remove it. It is still there." }
    public static func gone(_ app: String) -> String { "It was already gone from \(app)." }
    public static let cannotDo = "Etc. cannot do this one yet. Nothing was saved."
    public static let receiptFailed = "Etc. could not write its receipt. Nothing was saved."
    public static let wasUndone = "This one was undone before. Nothing was saved."
    public static let edited = "You changed it, so I left it."
    public static let nothingToUndo = "There is nothing to undo here."
}

/// The integration rules, the same for every action:
///
/// - perform once, then read the item back by identifier and compare every saved value before Done
/// - the same proposal (a retry, a second click, an unknown acknowledgement) never makes a second item
/// - Undo deletes only what is unchanged since the save; an edited item stays
/// - one receipt per proposal, written before and after, so it survives a quit
/// Permission and network calls suspend this actor. Keep one mutation in flight across those awaits.
public actor ActionService {
    private let target: ActionTarget
    // Future destinations must qualify separately before speech can create anything.
    nonisolated var supportsSpokenReminder: Bool { target is ReminderTarget }
    private let book: ReceiptBook
    private let now: @Sendable () -> Date
    private let injectedAPI: NativeReminderAPI?
    private var busy = false

    public init(target: ActionTarget, book: ReceiptBook, now: @escaping @Sendable () -> Date = { Date() }) {
        self.target = target
        self.book = book
        self.now = now
        self.injectedAPI = nil
    }

    init(target: ActionTarget, book: ReceiptBook, api: NativeReminderAPI) {
        self.target = target
        self.book = book
        self.now = { Date() }
        self.injectedAPI = api
    }

    public func save(offer: PillOffer, forwarded: Bool, started: ContinuousClock.Instant? = nil,
                     progress: (@Sendable (Int) async -> Void)? = nil) async -> SaveOutcome {
        await save(offer: offer, forwarded: forwarded, started: started, stopped: { false }, progress: progress)
    }

    func save(offer: PillOffer, forwarded: Bool, started: ContinuousClock.Instant? = nil,
              stopped: @Sendable () async -> Bool,
                     progress: (@Sendable (Int) async -> Void)? = nil) async -> SaveOutcome {
        let app = target.appName
        guard !busy else { return .failed("Etc. is still checking the last change.") }
        busy = true
        defer { busy = false }

        if let old = book.find(proposalID: offer.proposalID) {
            guard old.caseID == offer.caseID, old.demo == offer.isDemo, old.kind == target.kind,
                  old.saved.isEmpty || old.saved["due"] == offer.due.iso else {
                return .failed(ActionMessage.cannotDo)
            }
            switch old.status {
            case .saved, .undoRefused:
                guard let id = old.itemID, matches(old, id: id) else {
                    return .failed(ActionMessage.notVerified(app))
                }
                return .alreadySaved(await deliver(old))
            case .undone:
                return .failed(ActionMessage.wasUndone)
            case .pending, .failed:
                if let id = old.itemID {
                    return await verify(old, id: id, started: nil, progress: progress)
                }
                // A crash between save and journaling the ID leaves ownership unknown.
                // A matching title and day never authorize adoption, deletion or a retry.
                guard old.saved.isEmpty, old.pendingReport == nil else {
                    return .failed(ActionMessage.notVerified(app))
                }
            }
        }

        guard forwarded || offer.isDemo else { return .failed(ActionMessage.cannotDo) }
        var receipt = Receipt(proposalID: offer.proposalID, offerID: offer.offerID, caseID: offer.caseID,
                              demo: offer.isDemo, kind: target.kind, status: .pending,
                              summary: target.summary(for: offer), forwarded: forwarded, at: now())
        receipt.offerRevision = offer.revision

        let interrupted = "Stopped before saving."
        if await stopped() { return await noWrite(receipt, interrupted) }
        var access = target.access()
        if access == .notAsked {
            access = await target.requestAccess()
            if await stopped() { return await noWrite(receipt, interrupted) }
        }
        guard access == .allowed else { return await noWrite(receipt, ActionMessage.accessOff(app)) }
        guard let place = target.place() else { return await noWrite(receipt, ActionMessage.noPlace(app)) }
        guard let values = target.snapshot(for: offer, placeID: place.id) else {
            return await noWrite(receipt, ActionMessage.cannotDo)
        }

        // Two proposals can refer to the same live item. Only the original earns a verified run.
        if var twin = book.findLive(kind: target.kind, saved: values), twin.demo == offer.isDemo,
           twin.caseID == offer.caseID, let id = twin.itemID, matches(twin, id: id) {
            twin.alsoProposals.append(offer.proposalID)
            twin.updatedAt = now()
            do { try book.put(twin) } catch { return await noWrite(receipt, ActionMessage.receiptFailed) }
            _ = await report(.notSaved, for: receipt)
            return .alreadySaved(twin)
        }

        receipt.saved = values
        receipt.placeName = place.name
        receipt.updatedAt = now()
        do { try book.put(receipt) } catch { return await noWrite(receipt, ActionMessage.receiptFailed) }

        let id: String
        do {
            id = try target.create(values)
            guard !id.isEmpty else { return fail(receipt, ActionMessage.notVerified(app)) }
        } catch {
            // The store may have committed even if the call failed. Do not release the reservation.
            return fail(receipt, ActionMessage.notVerified(app))
        }
        receipt.itemID = id
        try? book.put(receipt)
        return await verify(receipt, id: id, started: started, progress: progress)
    }

    public func undo(proposalID: String) async -> UndoResult {
        guard !busy else { return .failed("Etc. is still checking the last change.") }
        busy = true
        defer { busy = false }
        let app = target.appName
        guard var receipt = book.find(proposalID: proposalID), receipt.kind == target.kind,
              receipt.canUndo, let id = receipt.itemID else { return .failed(ActionMessage.nothingToUndo) }
        guard target.access() == .allowed else { return .failed("\(app) access is off. Nothing was changed.") }
        guard let item = target.read(id: id) else {
            receipt.status = .undone
            receipt.note = ActionMessage.gone(app)
            receipt.updatedAt = now()
            try? book.put(receipt)
            return .alreadyGone
        }
        guard item.id == id, item.snapshot == receipt.saved else {
            receipt.status = .undoRefused
            receipt.note = ActionMessage.edited
            receipt.updatedAt = now()
            try? book.put(receipt)
            return .refused
        }
        do { try target.delete(id: id, matching: receipt.saved) } catch {
            return .failed(ActionMessage.notDeleted(app))
        }
        guard target.access() == .allowed, target.read(id: id) == nil else {
            return .failed(ActionMessage.notDeleted(app))
        }
        receipt.status = .undone
        receipt.note = ""
        receipt.updatedAt = now()
        if receipt.offerRevision != nil && !receipt.demo { receipt.pendingReport = .undone }
        try? book.put(receipt)
        _ = await deliver(receipt)
        return .removed
    }

    private func matches(_ receipt: Receipt, id: String) -> Bool {
        guard !receipt.saved.isEmpty, target.access() == .allowed, let item = target.read(id: id) else { return false }
        return item.id == id && item.snapshot == receipt.saved
    }

    private func verify(_ receipt: Receipt, id: String, started: ContinuousClock.Instant?,
                        progress: (@Sendable (Int) async -> Void)?) async -> SaveOutcome {
        var receipt = receipt
        guard matches(receipt, id: id) else { return fail(receipt, ActionMessage.notVerified(target.appName)) }
        if let started {
            let time = started.duration(to: .now).components
            receipt.elapsedMS = max(0, Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000))
        }
        receipt.status = .saved
        receipt.note = ""
        receipt.updatedAt = now()
        if receipt.offerRevision != nil && !receipt.demo { receipt.pendingReport = .finished }
        do { try book.put(receipt) } catch { return .failed(ActionMessage.notVerified(target.appName)) }
        await progress?(3)
        return .saved(await deliver(receipt))
    }

    private func report(_ kind: NativeReminderAPI.Kind, for receipt: Receipt) async -> Bool {
        guard !receipt.demo, receipt.forwarded, receipt.kind == "reminder" else { return true }
        if let injectedAPI { return await injectedAPI.send(kind, receipt: receipt) }
        guard let api = await BackendSupervisor.reminderAPI else { return false }
        return await api.send(kind, receipt: receipt)
    }

    private func deliver(_ receipt: Receipt) async -> Receipt {
        guard let kind = receipt.pendingReport else { return receipt }
        var result = receipt
        if await report(kind, for: receipt) { result.pendingReport = nil }
        else { return receipt }
        try? book.put(result)
        return result
    }

    private func noWrite(_ receipt: Receipt, _ message: String) async -> SaveOutcome {
        var receipt = receipt
        receipt.saved = [:]
        _ = await report(.notSaved, for: receipt)
        return fail(receipt, message)
    }

    private func fail(_ receipt: Receipt, _ message: String) -> SaveOutcome {
        var receipt = receipt
        receipt.status = .failed
        receipt.note = message
        receipt.updatedAt = now()
        try? book.put(receipt)
        return .failed(message)
    }
}
