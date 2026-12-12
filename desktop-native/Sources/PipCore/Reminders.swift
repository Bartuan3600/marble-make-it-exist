import Foundation

/// The four things Pip compares before it says Done and before it deletes on Undo.
public struct ReminderValues: Equatable, Sendable {
    public var title: String
    public var due: DayDate?
    public var listID: String
    public var completed: Bool

    public init(title: String, due: DayDate?, listID: String, completed: Bool) {
        self.title = title
        self.due = due
        self.listID = listID
        self.completed = completed
    }

    public var snapshot: ItemSnapshot {
        ["title": title, "due": due?.iso ?? "", "list": listID, "completed": completed ? "yes" : "no"]
    }
}

public struct StoredReminder: Equatable, Sendable {
    public var id: String
    public var values: ReminderValues
    public var createdAt: Date?

    public init(id: String, values: ReminderValues, createdAt: Date? = nil) {
        self.id = id
        self.values = values
        self.createdAt = createdAt
    }

    var item: StoredItem { StoredItem(id: id, snapshot: values.snapshot, createdAt: createdAt) }
}

/// Apple Reminders behind a small seam. The real one is EventKitReminderStore; tests use a fake.
public protocol ReminderStore: Sendable {
    func access() -> ActionAccess
    func requestAccess() async -> ActionAccess
    func defaultList() -> (id: String, name: String)?
    /// Saves one all-day reminder and returns its identifier.
    func create(title: String, due: DayDate, listID: String) throws -> String
    /// A fresh read from the store by identifier. nil: no such reminder.
    func fetch(id: String) -> StoredReminder?
    /// Open reminders in that list with exactly this title and day.
    func find(title: String, due: DayDate, listID: String) -> [StoredReminder]
    func delete(id: String) throws
}

public enum ReminderTitle {
    /// The watcher's default case pattern (backend/watch/core.py DEFAULT_CASE_REGEX), anchored.
    private static let caseID = try! NSRegularExpression(pattern: #"^[A-Z]{1,5}-\d{2,6}$"#)

    /// A fixed template plus the case id from the offer: "Follow up INV-204".
    /// Nothing from the mail is ever copied in; an id that is not a plain case id is left out.
    public static func make(caseID id: String) -> String {
        let range = NSRange(id.startIndex..., in: id)
        return caseID.firstMatch(in: id, range: range) != nil ? "Follow up \(id)" : "Follow up"
    }
}

/// The first action: one all-day Apple Reminder in the default list, due on the offer's follow-up day.
public struct ReminderTarget: ActionTarget {
    public let kind = "reminder"
    public let appName = "Reminders"
    private let store: ReminderStore

    public init(store: ReminderStore) {
        self.store = store
    }

    public func access() -> ActionAccess { store.access() }
    public func requestAccess() async -> ActionAccess { await store.requestAccess() }
    public func place() -> (id: String, name: String)? { store.defaultList() }

    public func snapshot(for offer: PillOffer, placeID: String) -> ItemSnapshot? {
        ReminderValues(title: ReminderTitle.make(caseID: offer.caseID), due: offer.due, listID: placeID,
                       completed: false).snapshot
    }

    public func summary(for offer: PillOffer) -> String {
        "Follow-up \(offer.due.label)" + (offer.realCaseID.map { " · \($0)" } ?? "")
    }

    public func create(_ snapshot: ItemSnapshot) throws -> String {
        guard let title = snapshot["title"], let list = snapshot["list"],
              let due = snapshot["due"].flatMap({ DayDate(iso: $0) }) else {
            throw NSError(domain: "Pip", code: 2, userInfo: [NSLocalizedDescriptionKey: "incomplete values"])
        }
        return try store.create(title: title, due: due, listID: list)
    }

    public func read(id: String) -> StoredItem? { store.fetch(id: id)?.item }

    public func find(_ snapshot: ItemSnapshot) -> [StoredItem] {
        guard let title = snapshot["title"], let list = snapshot["list"],
              let due = snapshot["due"].flatMap({ DayDate(iso: $0) }) else { return [] }
        return store.find(title: title, due: due, listID: list).map(\.item)
    }

    public func delete(id: String) throws { try store.delete(id: id) }
}
