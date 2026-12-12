import AppKit
import EventKit
import WebKit

private struct ExampleFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// The packaged, offline ClearLedger form gets a private data store for each run.
/// No JavaScript runs in a user tab, and no global keyboard or mouse events are sent.
@MainActor
final class TeachPortal {
    private var window: NSWindow?

    func close() {
        window?.close()
        window = nil
    }

    func run(repo: URL, rows: [[String]]) async throws -> String {
        let url = repo.appendingPathComponent("demo-kit/case-3-expense-portal/expense-portal.html")
        let page = try String(contentsOf: url, encoding: .utf8)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1050, height: 740),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = "ClearLedger · Local example"
        panel.contentView = web
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        window = panel
        web.loadHTMLString(page, baseURL: nil)
        for _ in 0..<100 {
            try await Task.sleep(nanoseconds: 50_000_000)
            if !web.isLoading { break }
        }
        let failed = ExampleFailure("The local form did not confirm the expected rows.")
        for (index, row) in rows.enumerated() {
            try Task.checkCancellation()
            guard panel.isVisible else { throw failed }
            let valid = try await web.callAsyncJavaScript("""
                const el = id => document.getElementById(id);
                const form = el('expense-form');
                if (!form || el('rows').rows.length !== index + 2) return false;
                for (const [i, id] of ['f-date','f-vendor','f-category','f-amount'].entries()) {
                    const field = el(id);
                    field.focus();
                    field.value = row[i];
                    field.dispatchEvent(new Event('input', {bubbles:true}));
                    field.dispatchEvent(new Event('change', {bubbles:true}));
                    await new Promise(resolve => setTimeout(resolve, 150));
                }
                form.requestSubmit();
                const tr = el('rows').rows[index + 2];
                return !!tr && row.every((v,i) => i === 3 ?
                    tr.cells[4].textContent.replace(/[^0-9,]/g,'') === v : tr.cells[i+1].textContent === v);
                """, arguments: ["row": row, "index": index], in: nil, contentWorld: .page)
            guard valid as? Bool == true else { throw failed }
        }
        let total = try await web.evaluateJavaScript("document.getElementById('total').textContent")
        guard let value = total as? String, value.contains("378,94") else { throw failed }
        return "6 expenses checked · \(value)"
    }
}

@MainActor
final class TeachReminders {
    private let store = EKEventStore()
    private var saved: [(id: String, date: Date?, created: Bool)] = []
    var hasChanges: Bool { !saved.isEmpty }

    func run(_ rows: [[String]]) async throws -> String {
        guard try await store.requestFullAccessToReminders() else {
            throw ExampleFailure("Allow Reminders access to run this example.")
        }
        let lists = store.calendars(for: .reminder).filter { $0.title == "Etc Demo" && $0.allowsContentModifications }
        guard lists.count == 1, let list = lists.first else {
            throw ExampleFailure("Create one writable Reminders list named Etc Demo.")
        }
        let predicate = store.predicateForReminders(in: [list])
        let existing: [EKReminder]? = await withCheckedContinuation { continuation in
            _ = store.fetchReminders(matching: predicate) { continuation.resume(returning: $0) }
        }
        guard let existing else { throw ExampleFailure("Could not check the Etc Demo list.") }
        try Task.checkCancellation()
        var pending: [(EKReminder, Bool)] = []
        var status = ""
        for row in rows {
            if row[0] == "Conflict" {
                let hits = existing.filter { !$0.isCompleted && $0.title == "Okapi: Rechnung \(row[1]) bis 14.12. bezahlen" }
                status = " · \(row[1]) paid, left unchanged"
                guard hits.count == 1, let hit = hits.first, !hit.hasRecurrenceRules else { continue }
                let alert = NSAlert()
                alert.messageText = "\(row[1]) was already paid."
                alert.informativeText = "Mark “\(hit.title ?? "")” complete in Etc Demo?"
                alert.addButton(withTitle: "Keep open")
                alert.addButton(withTitle: "Mark complete")
                guard alert.runModal() == .alertSecondButtonReturn else { continue }
                hit.isCompleted = true
                pending.append((hit, false))
                status = " · \(row[1]) completed"
            } else {
                guard !existing.contains(where: { $0.title == row[0] }) else {
                    throw ExampleFailure("A reminder with that title already exists. Review the list before retrying.")
                }
                let parts = row[1].split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
                guard parts.count == 5 else { throw ExampleFailure("Missing due date.") }
                let new = EKReminder(eventStore: store)
                new.calendar = list
                new.title = row[0]
                new.notes = row[2]
                new.dueDateComponents = DateComponents(calendar: Calendar(identifier: .gregorian),
                    year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4])
                pending.append((new, true))
            }
        }
        try Task.checkCancellation()
        guard !pending.isEmpty else { throw ExampleFailure("Already paid. No reminder changed.") }
        for (item, _) in pending { try store.save(item, commit: false) }
        try store.commit()
        let expected = pending.map { ($0.0.calendarItemIdentifier, $0.0.title, $0.0.dueDateComponents, $0.1) }
        let listID = list.calendarIdentifier
        saved = pending.map { ($0.0.calendarItemIdentifier, $0.0.lastModifiedDate, $0.1) }
        store.reset()
        for (id, title, due, created) in expected {
            guard let actual = store.calendarItem(withIdentifier: id) as? EKReminder,
                  actual.calendar.calendarIdentifier == listID, actual.title == title,
                  actual.isCompleted == !created, actual.dueDateComponents?.day == due?.day,
                  actual.dueDateComponents?.year == due?.year, actual.dueDateComponents?.month == due?.month,
                  actual.dueDateComponents?.hour == due?.hour, actual.dueDateComponents?.minute == due?.minute
            else { throw ExampleFailure("Check the saved reminders before continuing.") }
        }
        return "\(pending.filter { $0.1 }.count) reminders created" + status
    }

    func undo() throws {
        store.reset()
        for change in saved {
            guard let item = store.calendarItem(withIdentifier: change.id) as? EKReminder,
                  change.date != nil, change.date == item.lastModifiedDate, item.calendar.title == "Etc Demo",
                  !item.hasRecurrenceRules else { throw ExampleFailure("A reminder changed.") }
            if change.created { try store.remove(item, commit: false) }
            else {
                item.isCompleted = false
                try store.save(item, commit: false)
            }
        }
        try store.commit()
        saved = []
    }
}
