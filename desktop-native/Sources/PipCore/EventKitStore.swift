import EventKit
import Foundation

/// Apple Reminders through EventKit. Used only after an explicit yes (save) or Undo.
public final class EventKitReminderStore: ReminderStore, @unchecked Sendable {
    private let store = EKEventStore()
    private let lock = NSLock()

    public init() {}

    public func access() -> ActionAccess {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: return .allowed          // read-back needs full access
        case .notDetermined: return .notAsked
        default: return .denied                    // denied, restricted, write-only
        }
    }

    public func requestAccess() async -> ActionAccess {
        _ = try? await store.requestFullAccessToReminders()
        return access()
    }

    public func defaultList() -> (id: String, name: String)? {
        lock.lock(); defer { lock.unlock() }
        guard let list = store.defaultCalendarForNewReminders() else { return nil }
        return (list.calendarIdentifier, list.title)
    }

    public func create(title: String, due: DayDate, listID: String) throws -> String {
        lock.lock(); defer { lock.unlock() }
        guard let list = store.calendar(withIdentifier: listID) else {
            throw NSError(domain: "Pip", code: 1, userInfo: [NSLocalizedDescriptionKey: "list not found"])
        }
        let reminder = EKReminder(eventStore: store)
        reminder.title = title               // fixed template + case id; never text from the mail
        reminder.calendar = list
        reminder.dueDateComponents = due.components   // year, month, day only: an all-day reminder
        try store.save(reminder, commit: true)
        return reminder.calendarItemIdentifier
    }

    public func fetch(id: String) -> StoredReminder? {
        lock.lock(); defer { lock.unlock() }
        store.reset()   // drop cached objects, so this is a real read from the Reminders database
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return nil }
        return Self.stored(reminder)
    }

    public func find(title: String, due: DayDate, listID: String) -> [StoredReminder] {
        lock.lock(); defer { lock.unlock() }
        guard let list = store.calendar(withIdentifier: listID) else { return [] }
        let predicate = store.predicateForIncompleteReminders(
            withDueDateStarting: nil, ending: nil, calendars: [list])
        let done = DispatchSemaphore(value: 0)
        var found: [StoredReminder] = []
        store.fetchReminders(matching: predicate) { reminders in
            found = (reminders ?? []).map(Self.stored).filter { $0.values.title == title && $0.values.due == due }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 5)
        return found
    }

    public func delete(id: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        try store.remove(reminder, commit: true)
    }

    private static func stored(_ reminder: EKReminder) -> StoredReminder {
        let parts = reminder.dueDateComponents
        var due: DayDate?
        // A reminder with a time of day is not the all-day item Pip saved.
        if let parts, parts.hour == nil, parts.minute == nil,
           let y = parts.year, let m = parts.month, let d = parts.day {
            due = DayDate(year: y, month: m, day: d)
        }
        return StoredReminder(
            id: reminder.calendarItemIdentifier,
            values: ReminderValues(title: reminder.title ?? "", due: due,
                                   listID: reminder.calendar?.calendarIdentifier ?? "",
                                   completed: reminder.isCompleted),
            createdAt: reminder.creationDate)
    }
}
