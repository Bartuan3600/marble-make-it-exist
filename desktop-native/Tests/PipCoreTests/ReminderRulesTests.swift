import XCTest
@testable import PipCore

/// Apple Reminders, faked: a dictionary plus switches for every way it can go wrong.
final class FakeReminderStore: ReminderStore, @unchecked Sendable {
    private let lock = NSLock()
    var accessNow: ActionAccess = .allowed
    var accessAfterAsking: ActionAccess = .allowed
    var list: (id: String, name: String)? = ("list-1", "Reminders")
    var failCreate = false
    var failDelete = false
    /// Changes what is stored at create time (a store that does not keep what it was given).
    var mangle: ((inout ReminderValues) -> Void)?
    var hideOnFetch = false
    private(set) var items: [String: StoredReminder] = [:]
    private(set) var createCalls = 0
    private(set) var deleteCalls = 0
    private(set) var askCalls = 0
    private var serial = 0

    func access() -> ActionAccess { accessNow }

    func requestAccess() async -> ActionAccess {
        askCalls += 1
        accessNow = accessAfterAsking
        return accessNow
    }

    func defaultList() -> (id: String, name: String)? { list }

    func create(title: String, due: DayDate, listID: String) throws -> String {
        try lock.withLock {
            createCalls += 1
            if failCreate { throw NSError(domain: "fake", code: 1) }
            serial += 1
            let id = "rem-\(serial)"
            var values = ReminderValues(title: title, due: due, listID: listID, completed: false)
            mangle?(&values)
            items[id] = StoredReminder(id: id, values: values, createdAt: Date())
            return id
        }
    }

    func fetch(id: String) -> StoredReminder? {
        lock.withLock { hideOnFetch ? nil : items[id] }
    }

    var beforeDelete: (() -> Void)?

    func delete(id: String, matching snapshot: ItemSnapshot) throws {
        beforeDelete?()
        try lock.withLock {
            guard items[id]?.values.snapshot == snapshot else { throw NSError(domain: "fake", code: 3) }
            deleteCalls += 1
            if failDelete { throw NSError(domain: "fake", code: 2) }
            items[id] = nil
        }
    }

    func removeExternally(_ id: String) {
        lock.withLock { items[id] = nil }
    }

    /// The person edits the reminder in the Reminders app.
    func edit(_ id: String, _ change: (inout ReminderValues) -> Void) {
        lock.withLock { if var item = items[id] { change(&item.values); items[id] = item } }
    }

    /// A reminder that appeared without Pip knowing its id (a save cut off before the receipt).
    func plant(title: String, due: DayDate, listID: String, createdAt: Date) -> String {
        lock.withLock {
            serial += 1
            let id = "rem-\(serial)"
            items[id] = StoredReminder(id: id, values: ReminderValues(title: title, due: due, listID: listID, completed: false),
                                       createdAt: createdAt)
            return id
        }
    }
}

final class ReminderRulesTests: XCTestCase {
    private var store: FakeReminderStore!
    private var book: ReceiptBook!
    private var service: ActionService!
    private let offer = Samples.offer
    private let day = DayDate(iso: "2026-12-14")!

    override func setUp() {
        reset()
    }

    private func reset() {
        store = FakeReminderStore()
        book = ReceiptBook(url: nil)
        service = ActionService(target: ReminderTarget(store: store), book: book)
    }

    private struct NotSaved: Error { let outcome: SaveOutcome }

    /// Saves and returns the receipt; throws (failing the test) on anything but a fresh save.
    @discardableResult
    private func mustSave(_ offer: PillOffer, with other: ActionService? = nil) async throws -> Receipt {
        let outcome = await (other ?? service).save(offer: offer, forwarded: true)
        guard case .saved(let receipt) = outcome else { throw NotSaved(outcome: outcome) }
        return receipt
    }

    // MARK: Save once, read back

    func testSaveCreatesExactlyOneAllDayReminderAndReadsItBack() async throws {
        let receipt = try await mustSave(offer)
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertEqual(store.items.count, 1)
        let item = try XCTUnwrap(store.items.values.first)
        XCTAssertEqual(item.values, ReminderValues(title: "Follow up INV-204", due: day, listID: "list-1", completed: false))
        XCTAssertEqual(receipt.status, .saved)
        XCTAssertEqual(receipt.kind, "reminder")
        XCTAssertEqual(receipt.itemID, item.id)
        XCTAssertEqual(receipt.proposalID, "prop-1")
        XCTAssertEqual(receipt.saved, ["title": "Follow up INV-204", "due": "2026-12-14", "list": "list-1", "completed": "no"])
        XCTAssertEqual(receipt.placeName, "Reminders")
        XCTAssertEqual(receipt.summary, "Follow-up Mon 14 Dec · INV-204")
        XCTAssertTrue(receipt.forwarded)
        XCTAssertEqual(book.all, [receipt])
    }

    func testTitleIsATemplatePlusTheCaseIDOnly() {
        XCTAssertEqual(ReminderTitle.make(caseID: "INV-204"), "Follow up INV-204")
        XCTAssertEqual(ReminderTitle.make(caseID: "INV-2026-0113"), "Follow up INV-2026-0113")
        XCTAssertEqual(ReminderTitle.make(caseID: "desktop-1a2b3c4d"), "Follow up", "a window hash is not a case id")
        XCTAssertEqual(ReminderTitle.make(caseID: ""), "Follow up")
        XCTAssertEqual(ReminderTitle.make(caseID: "INV-204 pay now http://x"), "Follow up", "free text never gets in")
        XCTAssertEqual(ReminderTitle.make(caseID: "INV-204\nBcc: x"), "Follow up")
    }

    func testProgressReportsTheReadBackStep() async {
        let steps = Steps()
        _ = await service.save(offer: offer, forwarded: true) { await steps.add($0) }
        let seen = await steps.all
        XCTAssertEqual(seen, [3])
    }

    func testReadBackMismatchIsAFailureNeverDone() async throws {
        for (name, mangle) in [
            ("title", { (v: inout ReminderValues) in v.title = "Follow up INV-999" }),
            ("day", { (v: inout ReminderValues) in v.due = DayDate(iso: "2026-12-15") }),
            ("no day", { (v: inout ReminderValues) in v.due = nil }),
            ("list", { (v: inout ReminderValues) in v.listID = "list-2" }),
            ("completed", { (v: inout ReminderValues) in v.completed = true }),
        ] as [(String, (inout ReminderValues) -> Void)] {
            reset()
            store.mangle = mangle
            let outcome = await service.save(offer: offer, forwarded: true)
            XCTAssertEqual(outcome, .failed("Etc. could not check it. Look in Reminders."), name)
            XCTAssertEqual(book.find(proposalID: "prop-1")?.status, .failed, name)
        }
    }

    func testReadBackFindsNothingIsAFailure() async throws {
        store.hideOnFetch = true
        let outcome = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(outcome, .failed("Etc. could not check it. Look in Reminders."))
        XCTAssertEqual(book.find(proposalID: "prop-1")?.status, .failed)
        // A later retry checks the same item again; it never creates a second one.
        store.hideOnFetch = false
        try await mustSave(offer)
        XCTAssertEqual(store.createCalls, 1)
    }

    // MARK: Permission

    func testDeniedPermissionSavesNothingAndSaysSo() async {
        store.accessNow = .denied
        let outcome = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(outcome, .failed("Reminders access is off. Nothing was saved."))
        XCTAssertEqual(store.createCalls, 0)
        XCTAssertEqual(store.askCalls, 0, "an answered prompt is not asked again")
        XCTAssertEqual(book.find(proposalID: "prop-1")?.status, .failed)
    }

    func testNotAskedYetAsksOnceThenRespectsANo() async {
        store.accessNow = .notAsked
        store.accessAfterAsking = .denied
        let outcome = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(outcome, .failed("Reminders access is off. Nothing was saved."))
        XCTAssertEqual(store.askCalls, 1)
        XCTAssertEqual(store.createCalls, 0)
    }

    func testNotAskedYetThenAllowedSaves() async throws {
        store.accessNow = .notAsked
        try await mustSave(offer)
        XCTAssertEqual(store.askCalls, 1)
    }

    func testRetryAfterPermissionWasGrantedSavesOnce() async throws {
        store.accessNow = .denied
        _ = await service.save(offer: offer, forwarded: true)
        store.accessNow = .allowed
        try await mustSave(offer)
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertEqual(book.all.count, 1, "one receipt per proposal")
    }

    func testNoDefaultListAndStoreErrorAreFailures() async {
        store.list = nil
        var outcome = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(outcome, .failed("Reminders has no default list. Nothing was saved."))
        store.list = ("list-1", "Reminders")
        store.failCreate = true
        outcome = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(outcome, .failed(ActionMessage.notVerified("Reminders")))
        XCTAssertTrue(store.items.isEmpty)
    }

    // MARK: Idempotency

    func testRetryForTheSameProposalNeverCreatesASecondReminder() async throws {
        let first = try await mustSave(offer)
        for _ in 0..<3 {
            let again = await service.save(offer: offer, forwarded: false)
            XCTAssertEqual(again, .alreadySaved(first))
        }
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(book.all.count, 1)
    }

    func testTwoSavesAtTheSameTimeCreateOne() async {
        async let a = service.save(offer: offer, forwarded: true)
        async let b = service.save(offer: offer, forwarded: true)
        _ = await (a, b)
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertEqual(store.items.count, 1)
    }

    func testRetryAfterARestartStillCreatesNothing() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pip-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("receipts.json")
        let first = ActionService(target: ReminderTarget(store: store), book: ReceiptBook(url: url))
        try await mustSave(offer, with: first)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600, "the receipts file is private")

        // A new process: new book from the same file, same store.
        let reopened = ReceiptBook(url: url)
        XCTAssertEqual(reopened.all.count, 1)
        let second = ActionService(target: ReminderTarget(store: store), book: reopened)
        guard case .alreadySaved = await second.save(offer: offer, forwarded: true) else { return XCTFail("should be already saved") }
        XCTAssertEqual(store.createCalls, 1)
        // And Undo still works after the restart.
        let undone = await second.undo(proposalID: "prop-1")
        XCTAssertEqual(undone, .removed)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(ReceiptBook(url: url).all.first?.status, .undone)
    }

    func testANewProposalForTheSameFollowUpReusesTheFirstReminder() async throws {
        let first = try await mustSave(offer)
        var again = offer   // the mail was noticed again: new offer, new proposal, same case and day
        again.offerID = "offer-later"
        again.proposalID = "prop-later"
        guard case .alreadySaved(let reused) = await service.save(offer: again, forwarded: true) else {
            return XCTFail("should reuse")
        }
        XCTAssertEqual(reused.itemID, first.itemID)
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertEqual(book.all.count, 1)
        // Undo through the later proposal removes that one reminder.
        let undone = await service.undo(proposalID: "prop-later")
        XCTAssertEqual(undone, .removed)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testADifferentDayOrCaseIsADifferentReminder() async throws {
        _ = await service.save(offer: offer, forwarded: true)
        var other = offer
        other.offerID = "offer-2"
        other.proposalID = "prop-2"
        other.caseID = "INV-411"
        try await mustSave(other)
        XCTAssertEqual(store.items.count, 2)
    }

    func testAnExactMatchWithoutAnOwnedIDCannotBeAdoptedOrDeleted() async throws {
        // The app stopped after Reminders saved the item but before Pip wrote the identifier down.
        let values = ReminderValues(title: "Follow up INV-204", due: day, listID: "list-1", completed: false)
        let now = Date()
        try book.put(Receipt(proposalID: "prop-1", offerID: offer.offerID, caseID: "INV-204", demo: false,
                             kind: "reminder", status: .pending, summary: "x", saved: values.snapshot,
                             placeName: "Reminders", at: now))
        let orphan = store.plant(title: "Follow up INV-204", due: day, listID: "list-1", createdAt: now)
        for _ in 0..<2 {
            let outcome = await service.save(offer: offer, forwarded: true)
            XCTAssertEqual(outcome, .failed(ActionMessage.notVerified("Reminders")))
        }
        let undo = await service.undo(proposalID: offer.proposalID)
        XCTAssertEqual(undo, .failed(ActionMessage.nothingToUndo))
        XCTAssertNotNil(store.fetch(id: orphan))
        XCTAssertEqual(store.createCalls, 0)
    }

    func testAnInterruptedSaveWithTwoCandidatesIsNotGuessed() async throws {
        let values = ReminderValues(title: "Follow up INV-204", due: day, listID: "list-1", completed: false)
        let now = Date()
        try book.put(Receipt(proposalID: "prop-1", offerID: offer.offerID, caseID: "INV-204", demo: false,
                             kind: "reminder", status: .pending, summary: "x", saved: values.snapshot, at: now))
        _ = store.plant(title: "Follow up INV-204", due: day, listID: "list-1", createdAt: now)
        _ = store.plant(title: "Follow up INV-204", due: day, listID: "list-1", createdAt: now)
        let outcome = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(outcome, .failed("Etc. could not check it. Look in Reminders."))
        XCTAssertEqual(store.createCalls, 0)
    }

    func testAnOldReminderOfTheUserIsNeverAdopted() async throws {
        let values = ReminderValues(title: "Follow up INV-204", due: day, listID: "list-1", completed: false)
        _ = store.plant(title: "Follow up INV-204", due: day, listID: "list-1", createdAt: Date().addingTimeInterval(-3600))
        try book.put(Receipt(proposalID: "prop-1", offerID: offer.offerID, caseID: "INV-204", demo: false,
                             kind: "reminder", status: .pending, summary: "x", saved: values.snapshot, at: Date()))
        let outcome = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(outcome, .failed(ActionMessage.notVerified("Reminders")))
        XCTAssertEqual(store.createCalls, 0, "an ambiguous prior write cannot be repeated")
    }

    // MARK: Undo

    func testEditBetweenInspectionAndDeletionIsPreserved() async throws {
        let saved = try await mustSave(offer)
        let id = try XCTUnwrap(saved.itemID)
        store.beforeDelete = { [weak store] in store?.edit(id) { $0.title = "My change" } }
        let result = await service.undo(proposalID: offer.proposalID)
        guard case .failed = result else { return XCTFail("Must preserve concurrent edits") }
        XCTAssertEqual(store.fetch(id: id)?.values.title, "My change")
        XCTAssertEqual(store.deleteCalls, 0)
    }

    func testUndoUnchangedDeletes() async throws {
        let receipt = try await mustSave(offer)
        let result = await service.undo(proposalID: "prop-1")
        XCTAssertEqual(result, .removed)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(book.find(proposalID: "prop-1")?.status, .undone)
        XCTAssertEqual(book.find(proposalID: "prop-1")?.itemID, receipt.itemID)
        // A second Undo has nothing to do; a new yes for the same proposal does not bring it back.
        let again = await service.undo(proposalID: "prop-1")
        XCTAssertEqual(again, .failed("There is nothing to undo here."))
        let resave = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(resave, .failed("This one was undone before. Nothing was saved."))
        XCTAssertEqual(store.createCalls, 1)
    }

    func testUndoRefusesWhenEditedByHand() async throws {
        for (name, change) in [
            ("title", { (v: inout ReminderValues) in v.title = "Call Sarah about INV-204" }),
            ("day", { (v: inout ReminderValues) in v.due = DayDate(iso: "2026-12-16") }),
            ("day removed", { (v: inout ReminderValues) in v.due = nil }),
            ("list", { (v: inout ReminderValues) in v.listID = "list-work" }),
            ("completed", { (v: inout ReminderValues) in v.completed = true }),
        ] as [(String, (inout ReminderValues) -> Void)] {
            reset()
            let receipt = try await mustSave(offer)
            store.edit(try XCTUnwrap(receipt.itemID), change)
            let result = await service.undo(proposalID: "prop-1")
            XCTAssertEqual(result, .refused, name)
            XCTAssertEqual(store.items.count, 1, "\(name): the edited reminder stays")
            XCTAssertEqual(store.deleteCalls, 0, name)
            let after = try XCTUnwrap(book.find(proposalID: "prop-1"))
            XCTAssertEqual(after.status, .undoRefused, name)
            XCTAssertEqual(after.note, "You changed it, so I left it.", name)
        }
    }

    func testUndoWorksAgainOnceTheEditIsTakenBack() async throws {
        let receipt = try await mustSave(offer)
        let id = try XCTUnwrap(receipt.itemID)
        store.edit(id) { $0.title = "Changed" }
        let refused = await service.undo(proposalID: "prop-1")
        XCTAssertEqual(refused, .refused)
        store.edit(id) { $0.title = "Follow up INV-204" }
        let removed = await service.undo(proposalID: "prop-1")
        XCTAssertEqual(removed, .removed)
    }

    func testUndoWhenTheReminderIsAlreadyGone() async throws {
        let receipt = try await mustSave(offer)
        store.removeExternally(try XCTUnwrap(receipt.itemID))
        let result = await service.undo(proposalID: "prop-1")
        XCTAssertEqual(result, .alreadyGone)
        XCTAssertEqual(book.find(proposalID: "prop-1")?.status, .undone)
    }

    func testUndoThatCannotDeleteSaysSoAndKeepsTheReceipt() async throws {
        _ = await service.save(offer: offer, forwarded: true)
        store.failDelete = true
        let result = await service.undo(proposalID: "prop-1")
        XCTAssertEqual(result, .failed("Reminders did not remove it. It is still there."))
        XCTAssertEqual(book.find(proposalID: "prop-1")?.status, .saved)
    }

    func testUndoForAnUnknownProposalDoesNothing() async {
        let result = await service.undo(proposalID: "prop-nope")
        XCTAssertEqual(result, .failed("There is nothing to undo here."))
    }

    func testUnreadableReceiptsFileIsKeptAsideNotLost() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pip-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("receipts.json")
        try Data("{broken".utf8).write(to: url)
        let book = ReceiptBook(url: url)
        XCTAssertTrue(book.all.isEmpty)
        XCTAssertNotNil(book.loadProblem)
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(kept.contains { $0.hasPrefix("receipts.unreadable-") }, "\(kept)")
    }
}

actor Steps {
    private(set) var all: [Int] = []
    func add(_ step: Int) { all.append(step) }
}
