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
    /// Existing items with exactly these values (to repair a save that was interrupted).
    func find(_ snapshot: ItemSnapshot) -> [StoredItem]
    func delete(id: String) throws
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
    public static func notVerified(_ app: String) -> String { "Pip could not check it. Look in \(app)." }
    public static func notDeleted(_ app: String) -> String { "\(app) did not remove it. It is still there." }
    public static func gone(_ app: String) -> String { "It was already gone from \(app)." }
    public static let cannotDo = "Pip cannot do this one yet. Nothing was saved."
    public static let receiptFailed = "Pip could not write its receipt. Nothing was saved."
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
/// An actor: calls run one at a time, so two saves for one proposal cannot interleave.
public actor ActionService {
    private let target: ActionTarget
    private let book: ReceiptBook
    private let now: @Sendable () -> Date

    public init(target: ActionTarget, book: ReceiptBook, now: @escaping @Sendable () -> Date = { Date() }) {
        self.target = target
        self.book = book
        self.now = now
    }

    /// Call only after an explicit yes that the feed did not answer as stale.
    public func save(offer: PillOffer, forwarded: Bool,
                     progress: (@Sendable (Int) async -> Void)? = nil) async -> SaveOutcome {
        let app = target.appName

        // 1. The same proposal again: never create twice.
        if let old = book.find(proposalID: offer.proposalID) {
            switch old.status {
            case .saved, .undoRefused:
                return .alreadySaved(old)
            case .undone:
                return .failed(ActionMessage.wasUndone)
            case .pending, .failed:
                if let id = old.itemID {
                    return await verify(old, id: id, progress: progress)   // created earlier: check it, never create again
                }
                if old.status == .pending {
                    switch adopt(old) {
                    case .one(let adopted, let id): return await verify(adopted, id: id, progress: progress)
                    case .unclear:
                        var unclear = old
                        return fail(&unclear, ActionMessage.notVerified(app))   // never guess, never create a second
                    case .none: break
                    }
                }
                // Nothing was created by the earlier try (no access, no list): a new try is fine.
            }
        }

        var receipt = book.find(proposalID: offer.proposalID) ?? Receipt(
            proposalID: offer.proposalID, offerID: offer.offerID, caseID: offer.caseID, demo: offer.isDemo,
            kind: target.kind, status: .pending, summary: target.summary(for: offer), forwarded: forwarded, at: now())
        receipt.forwarded = forwarded

        // 2. Permission. The system prompt, if any, is macOS's own.
        var access = target.access()
        if access == .notAsked { access = await target.requestAccess() }
        guard access == .allowed else { return fail(&receipt, ActionMessage.accessOff(app)) }
        guard let place = target.place() else { return fail(&receipt, ActionMessage.noPlace(app)) }
        guard let values = target.snapshot(for: offer, placeID: place.id) else {
            return fail(&receipt, ActionMessage.cannotDo)
        }

        // 3. Another proposal for the same thing (the mail was noticed again) whose item is still
        //    there, unchanged: answer with that one instead of a second item.
        if var twin = book.findLive(kind: target.kind, saved: values), twin.proposalID != offer.proposalID,
           let id = twin.itemID, target.read(id: id)?.snapshot == values {
            twin.alsoProposals.append(offer.proposalID)
            twin.updatedAt = now()
            try? book.put(twin)
            return .alreadySaved(twin)
        }

        // 4. Write the intent first, so a stop between "saved" and "written down" can be repaired.
        receipt.status = .pending
        receipt.note = ""
        receipt.saved = values
        receipt.placeName = place.name
        receipt.updatedAt = now()
        do { try book.put(receipt) } catch { return .failed(ActionMessage.receiptFailed) }

        // 5. Perform: exactly one item.
        let id: String
        do {
            id = try target.create(values)
        } catch {
            return fail(&receipt, ActionMessage.notSaved(app))
        }
        receipt.itemID = id
        receipt.updatedAt = now()
        try? book.put(receipt)

        // 6. Verify by read-back before saying Done.
        return await verify(receipt, id: id, progress: progress)
    }

    /// Undo for the proposal (or any later proposal answered by the same receipt).
    public func undo(proposalID: String) -> UndoResult {
        let app = target.appName
        guard var receipt = book.find(proposalID: proposalID), receipt.canUndo, let id = receipt.itemID else {
            return .failed(ActionMessage.nothingToUndo)
        }
        guard target.access() == .allowed else { return .failed("\(app) access is off. Nothing was changed.") }
        guard let item = target.read(id: id) else {
            receipt.status = .undone
            receipt.note = ActionMessage.gone(app)
            receipt.updatedAt = now()
            try? book.put(receipt)
            return .alreadyGone
        }
        guard item.snapshot == receipt.saved else {
            receipt.status = .undoRefused
            receipt.note = ActionMessage.edited
            receipt.updatedAt = now()
            try? book.put(receipt)
            return .refused
        }
        do { try target.delete(id: id) } catch { return .failed(ActionMessage.notDeleted(app)) }
        guard target.read(id: id) == nil else { return .failed(ActionMessage.notDeleted(app)) }
        receipt.status = .undone
        receipt.note = ""
        receipt.updatedAt = now()
        try? book.put(receipt)
        return .removed
    }

    // MARK: Internals

    private func verify(_ receipt: Receipt, id: String,
                        progress: (@Sendable (Int) async -> Void)?) async -> SaveOutcome {
        var receipt = receipt
        receipt.itemID = id
        await progress?(3)
        guard !receipt.saved.isEmpty, target.read(id: id)?.snapshot == receipt.saved else {
            return fail(&receipt, ActionMessage.notVerified(target.appName))
        }
        receipt.status = .saved
        receipt.note = ""
        receipt.updatedAt = now()
        do { try book.put(receipt) } catch {
            // The item exists and is right, but Pip could not write it down: say so, never "Done".
            return .failed(ActionMessage.notVerified(target.appName))
        }
        return .saved(receipt)
    }

    private enum Adoption {
        case none, unclear
        case one(Receipt, id: String)
    }

    /// A receipt left "pending" without an identifier: the app stopped between the save and the note.
    /// If exactly one matching item was created since then, it is ours. More than one: unclear.
    private func adopt(_ receipt: Receipt) -> Adoption {
        guard !receipt.saved.isEmpty else { return .none }   // it never got as far as the save
        guard target.access() == .allowed else { return .unclear }
        let since = receipt.updatedAt.addingTimeInterval(-2)
        let matches = target.find(receipt.saved).filter { ($0.createdAt ?? .distantPast) >= since }
        guard let match = matches.first else { return .none }
        guard matches.count == 1 else { return .unclear }
        var adopted = receipt
        adopted.itemID = match.id
        adopted.updatedAt = now()
        try? book.put(adopted)
        return .one(adopted, id: match.id)
    }

    private func fail(_ receipt: inout Receipt, _ message: String) -> SaveOutcome {
        receipt.status = .failed
        receipt.note = message
        receipt.updatedAt = now()
        try? book.put(receipt)
        return .failed(message)
    }
}
