import XCTest
@testable import PipCore

final class SavedRoutineTests: XCTestCase {
    private final class Memory: TableWriter, @unchecked Sendable {
        var state: TableState
        var failAt: Int?
        init(_ state: TableState) { self.state = state }
        func read() throws -> TableState { state }
        func replace(row: Int, expected: TableState, with values: [String]) throws {
            guard state == expected, row != failAt else { throw CocoaError(.fileWriteUnknown) }
            state.rows[row - 2] = values
        }
    }

    private let blank = ["", "", ""]
    private let headers = ["Invoice", "Vendor", "Amount"]
    private let invoices = [["INV-001", "Fictional Paper", "€12"], ["INV-002", "Acme", "€15"],
                            ["INV-003", "Maple Works", "€800"], ["INV-004", "Blue Sky", "€25"]]

    private func table(_ name: String, _ rows: [[String]], sheet: String = "Work") -> Memory {
        Memory(TableState(documentID: "/tmp/example.numbers", sheet: sheet, table: name, headers: headers, rows: rows))
    }

    private func batch(_ book: SavedRoutineBook, _ log: Memory, source: Memory? = nil) -> TableBatch {
        TableBatch(table: log, source: source ?? table("Invoices", invoices), key: "Invoice",
                   savedRoutines: book, today: { "today" })
    }

    func testTeachConfirmVerifyNameRestartOfferApproveUndoRemove() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let book = SavedRoutineBook(url: file)
        let log = table("Log", Array(repeating: blank, count: 4))
        let first = batch(book, log)
        let baseline = await first.observe()
        XCTAssertNil(baseline)
        log.state.rows[0] = invoices[0]
        let seen = await first.observe()
        let run = try XCTUnwrap(seen)
        XCTAssertNil(run.candidate)
        let sentence = "Always skip Acme"
        let draft = await first.previewRule(sentence, for: run.id)
        let preview = try XCTUnwrap(draft)
        XCTAssertEqual(preview.skippedSummary, "1 skipped · Acme")
        XCTAssertEqual(preview.preview.rows.map(\.caseID), ["INV-003", "INV-004"])
        XCTAssertTrue(book.unsaved.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let stale = await first.approve(run.id)
        let premature = await first.approve(preview.id)
        XCTAssertNil(stale)
        XCTAssertNil(premature)
        XCTAssertTrue(book.confirm(sentence, scope: .routine, for: preview))
        XCTAssertTrue(book.all.isEmpty)
        XCTAssertEqual(book.unsaved.first?.rules, [sentence])
        let changed = await first.applyLimit(preview.id)
        let final = try XCTUnwrap(changed)
        XCTAssertEqual(final.preview.rows, preview.preview.rows)
        XCTAssertEqual(log.state.rows[1], blank)
        let finished = await first.approve(final.id)
        XCTAssertEqual(finished?.skippedSummary, "1 skipped · Acme")
        let candidate = try XCTUnwrap(finished?.candidate)
        XCTAssertEqual(candidate.key, "Invoice")
        XCTAssertEqual(candidate.columns.map(\.source), headers)
        XCTAssertEqual(candidate.suggestedName, "Log invoices")
        XCTAssertTrue(book.save(candidate, name: "Weekly invoices"))
        XCTAssertFalse(book.save(candidate, name: "Overwrite"))
        XCTAssertTrue(book.unsaved.isEmpty)
        let json = try String(contentsOf: file, encoding: .utf8)
        for value in ["INV-00", "Maple Works", "Blue Sky", "Fictional Paper", "€800"] {
            XCTAssertFalse(json.contains(value), "No row values in routine storage")
        }
        let restarted = SavedRoutineBook(url: file)
        let saved = try XCTUnwrap(restarted.all.first)
        XCTAssertEqual(saved.name, "Weekly invoices")
        XCTAssertEqual(saved.learnedID, LearnedRoutine.id(of: run))
        XCTAssertEqual(saved.sourceDocument, "/tmp/example.numbers")
        XCTAssertEqual(saved.sheet, "Work")
        XCTAssertEqual(saved.sourceSheet, "Work")
        XCTAssertEqual(saved.rules, [sentence])
        let next = table("Log", Array(repeating: blank, count: 4))
        let other = batch(restarted, table("Log", next.state.rows, sheet: "Other"))
        let unrelated = await other.observe()
        XCTAssertNil(unrelated)
        let fresh = batch(restarted, next)
        let offer = await fresh.observe()
        let review = try XCTUnwrap(offer)
        XCTAssertEqual(review.fromRoutine, "Weekly invoices")
        XCTAssertTrue(review.isKnown)
        XCTAssertEqual(review.preview.rows.map(\.caseID), ["INV-001", "INV-003", "INV-004"])
        XCTAssertEqual(next.state.rows[0], blank)
        let result = await fresh.approve(review.id)
        XCTAssertEqual(result?.phase, .done)
        XCTAssertNil(result?.candidate)
        XCTAssertEqual(next.state.rows, [invoices[0], invoices[2], invoices[3], blank])
        let undo = await fresh.undo(review.id)
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(next.state.rows, Array(repeating: blank, count: 4))
        let again = batch(restarted, next)
        let pending = await again.observe()
        XCTAssertTrue(restarted.remove(saved.id))
        let revoked = await again.approve(try XCTUnwrap(pending).id)
        XCTAssertNil(revoked)
        XCTAssertTrue(SavedRoutineBook(url: file).all.isEmpty)
        let removed = await batch(restarted, next).observe()
        XCTAssertNil(removed)
    }

    func testNeverForAcmePreviewsExclusionButNeverSkipIsOnlyANote() async throws {
        let book = SavedRoutineBook(url: nil)
        let log = table("Log", [invoices[0], blank, blank, blank])
        let engine = batch(book, log)
        let first = await engine.prepare()
        let run = try XCTUnwrap(first)
        let preview = await engine.previewRule("Never for Acme.", for: run.id)
        XCTAssertEqual(preview?.preview.rows.map(\.caseID), ["INV-003", "INV-004"])
        XCTAssertTrue(book.unsaved.isEmpty)
        XCTAssertFalse(SavedRoutineBook.isActionable("Never skip Acme"))
        XCTAssertEqual(log.state.rows[1], blank)
    }

    func testCancelDraftAndRespectScopedAndGlobalRules() async throws {
        let book = SavedRoutineBook(url: nil)
        let log = table("Log", [invoices[0], blank, blank, blank])
        let engine = batch(book, log)
        let first = await engine.prepare()
        let run = try XCTUnwrap(first)
        let draft = await engine.previewRule("Always skip Acme", for: run.id)
        let reset = await engine.applyLimit(try XCTUnwrap(draft).id)
        let restored = try XCTUnwrap(reset)
        XCTAssertEqual(restored.preview, run.preview)
        XCTAssertTrue(book.unsaved.isEmpty)
        let rule = "Always skip invoices over €100"
        XCTAssertTrue(book.confirm(rule, scope: .everywhere, for: restored))
        XCTAssertTrue(book.confirm("Always skip Acme", scope: .routine, for: restored))
        let changed = await engine.applyLimit(restored.id)
        XCTAssertEqual(changed?.preview.rows.map(\.caseID), ["INV-004"])
        XCTAssertEqual(changed?.skippedSummary, "2 skipped · Acme, over €100")
        let other = await batch(book, table("Other", log.state.rows)).prepare()
        XCTAssertEqual(other?.preview.rows.map(\.caseID), ["INV-002", "INV-004"])
        XCTAssertTrue(book.removeRule(rule, routineID: nil))
        XCTAssertTrue(book.removeRule("Always skip Acme", routineID: try XCTUnwrap(book.unsaved.first).id))
        XCTAssertTrue(book.everywhere.isEmpty)
        XCTAssertTrue(book.unsaved.isEmpty)
    }

    func testFailedRunCannotBeSavedAndNotesDoNotChangeRows() async throws {
        let book = SavedRoutineBook(url: nil)
        let log = table("Log", [invoices[0], blank, blank, blank])
        let engine = batch(book, log)
        let first = await engine.prepare()
        let run = try XCTUnwrap(first)
        let note = "Always sort by the latest date"
        XCTAssertFalse(SavedRoutineBook.isActionable(note))
        XCTAssertTrue(book.confirm(note, scope: .routine, for: run))
        let changed = await engine.applyLimit(run.id)
        let review = try XCTUnwrap(changed)
        XCTAssertEqual(review.preview.rows, run.preview.rows)
        log.failAt = 4
        let result = await engine.approve(review.id)
        XCTAssertEqual(result?.phase, .failed(2))
        XCTAssertEqual(result?.preview.verifiedCount, 1)
        XCTAssertNil(result?.candidate)
        XCTAssertEqual(book.unsaved.first?.rules, [note])
    }

    func testManualExclusionSurvivesRulePreviewAndConfirmation() async throws {
        let book = SavedRoutineBook(url: nil)
        let log = table("Log", [invoices[0], blank, blank, blank])
        let engine = batch(book, log)
        let first = await engine.prepare()
        let shorter = await engine.revise(try XCTUnwrap(first).id) { review in
            var next = review
            next.rows.removeLast()
            return next
        }
        let rule = "Always skip Acme"
        let proposed = await engine.previewRule(rule, for: try XCTUnwrap(shorter).id)
        let draft = try XCTUnwrap(proposed)
        XCTAssertEqual(draft.skippedSummary, "2 skipped · Acme, your choice")
        XCTAssertTrue(book.confirm(rule, scope: .routine, for: draft))
        let changed = await engine.applyLimit(draft.id)
        let done = await engine.approve(try XCTUnwrap(changed).id)
        XCTAssertEqual(done?.skippedSummary, draft.skippedSummary)
        let record = TableRecord(startedAt: Date(), run: try XCTUnwrap(done))
        let encoded = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(TableRecord.self, from: encoded).skippedSummary, draft.skippedSummary)
        XCTAssertEqual(log.state.rows, [invoices[0], invoices[2], blank, blank])
    }

    func testFreshInvoicesUseSavedKeyAndOnlyOfferMissingRows() async throws {
        let book = SavedRoutineBook(url: nil)
        let log = table("Log", [invoices[0], blank, blank, blank, blank, blank])
        let first = batch(book, log)
        let offer = await first.prepare()
        let done = await first.approve(try XCTUnwrap(offer).id)
        XCTAssertTrue(book.save(try XCTUnwrap(done?.candidate), name: "Weekly invoices"))
        let source = table("Invoices", invoices + [["INV-005", "Acme", "€3"], ["INV-006", "Rowan", "€4"]])
        // The watcher's leftmost unique column can change between weeks.
        let explicit = TableBatch(table: log, source: source, key: "Vendor", savedRoutines: book, today: { "later" })
        let wrong = await explicit.observe()
        XCTAssertNil(wrong)
        let auto = TableBatch(table: log, source: source, key: "Vendor", savedRoutines: book,
                              discoverSavedKey: true, today: { "later" })
        let next = await auto.observe()
        let shown = try XCTUnwrap(next)
        XCTAssertEqual(shown.preview.key, "Invoice")
        XCTAssertEqual(shown.preview.rows.map(\.caseID), ["INV-005", "INV-006"])
        let sentence = "Never copy invoices from Acme"
        XCTAssertTrue(SavedRoutineBook.isActionable(sentence))
        XCTAssertTrue(SavedRoutineBook.isActionable("Never include invoices over €100"))
        XCTAssertFalse(SavedRoutineBook.isActionable("Never skip Acme"))
        let draft = await auto.previewRule(sentence, for: shown.id)
        let proposal = try XCTUnwrap(draft)
        XCTAssertEqual(proposal.skippedSummary, "1 skipped · Acme")
        XCTAssertTrue(book.confirm(sentence, scope: .routine, for: proposal))
        let narrowed = await auto.applyLimit(proposal.id)
        XCTAssertEqual(narrowed?.preview.rows.map(\.caseID), ["INV-006"])
        XCTAssertEqual(book.all.first?.rules, [sentence])
        source.state.rows[5][2] = "€12"
        let stale = await auto.approve(try XCTUnwrap(narrowed).id)
        XCTAssertEqual(stale?.preview.verifiedCount, 0)
        XCTAssertEqual(log.state.rows[4], blank)
    }

    func testOneOffLimitNeverPersistsOrWidensOnRuleChanges() async throws {
        let book = SavedRoutineBook(url: nil)
        let log = table("Log", [invoices[0], blank, blank, blank])
        let first = batch(book, log)
        let prepared = await first.prepare()
        let run = try XCTUnwrap(prepared)
        let oneOff = await first.applyOnce(AmountLimit(unit: "€", value: 100), for: run.id)
        let changed = try XCTUnwrap(oneOff)
        XCTAssertEqual(changed.skippedSummary, "1 skipped · over €100")
        XCTAssertTrue(book.everywhere.isEmpty)
        XCTAssertTrue(book.unsaved.isEmpty)
        XCTAssertTrue(book.confirm("Always skip Acme", scope: .routine, for: changed))
        let refresh = await first.applyLimit(changed.id)
        XCTAssertEqual(refresh?.preview.rows.map(\.caseID), ["INV-004"])
        let newSession = await batch(book, log).prepare()
        XCTAssertEqual(newSession?.preview.rows.map(\.caseID), ["INV-003", "INV-004"])
        let allSkipped = await first.applyOnce(AmountLimit(unit: "€", value: 5), for: try XCTUnwrap(refresh).id)
        XCTAssertNil(allSkipped)
        let summary = await first.nothingLeftSummary
        XCTAssertEqual(summary, "3 skipped · Acme, over €5")
        let pending = await first.pendingReviewID
        XCTAssertNil(pending)
        XCTAssertEqual(log.state.rows[1], blank)
    }

    func testAllExcludedIsAReceiptOnceAndNeverAnOffer() async throws {
        let book = SavedRoutineBook(url: nil)
        let log = table("Log", [invoices[0], blank, blank, blank])
        let first = batch(book, log)
        let prepared = await first.prepare()
        let done = await first.approve(try XCTUnwrap(prepared).id)
        XCTAssertTrue(book.save(try XCTUnwrap(done?.candidate), name: "Weekly invoices"))
        let empty = table("Log", [blank, blank, blank, blank])
        let later = batch(book, empty)
        let seen = await later.observe()
        let offer = try XCTUnwrap(seen)
        XCTAssertTrue(book.confirm("Always skip invoices over €1", scope: .routine, for: offer))
        let revised = await later.applyLimit(offer.id)
        XCTAssertNil(revised)
        let summary = await later.nothingLeftSummary
        XCTAssertEqual(summary, "4 skipped · over €1")
        let next = batch(book, empty)
        let allSkipped = await next.observe()
        let receipt = await next.nothingLeftSummary
        XCTAssertNil(allSkipped)
        XCTAssertEqual(receipt, summary)
        let again = await next.observe()
        let quiet = await next.nothingLeftSummary
        XCTAssertNil(again)
        XCTAssertNil(quiet)
        XCTAssertEqual(empty.state.rows, [blank, blank, blank, blank])
    }

    func testLateUndoAfterWatchRenewalStaysQuietUntilNewInput() async throws {
        let book = SavedRoutineBook(url: nil)
        let log = table("Log", [invoices[0], blank, blank, blank, blank])
        let source = table("Invoices", invoices)
        let first = batch(book, log, source: source)
        let prepared = await first.prepare()
        let run = try XCTUnwrap(prepared)
        let done = await first.approve(run.id)
        XCTAssertTrue(book.save(try XCTUnwrap(done?.candidate), name: "Weekly invoices"))
        let renewed = batch(book, log, source: source)
        await renewed.inheritQuiet(from: first)
        let afterRun = await renewed.observe()
        XCTAssertNil(afterRun)
        let undo = await first.undo(run.id)
        XCTAssertEqual(undo, .removed)
        let afterUndo = await renewed.observe()
        XCTAssertNil(afterUndo)
        let summary = await renewed.nothingLeftSummary
        XCTAssertNil(summary)
        source.state.rows.append(["INV-005", "Fictional Blue", "€85"])
        let newOffer = await renewed.observe()
        XCTAssertEqual(newOffer?.fromRoutine, "Weekly invoices")
        XCTAssertEqual(newOffer?.preview.rows.last?.caseID, "INV-005")
    }

    func testBareTotalOnlyTeachesAnExactSingleCurrencyMoneyColumn() async throws {
        for (header, typed, raw, other, expected) in [
            ("Total", "1840", nil, "€620.00", true),
            ("Total", "1840", 1840.0, "€620.00", true),
            ("Total", "1840", 1840.001, "€620.00", false),
            ("Total", "1840", nil, "$620.00", false),
            ("Total", "$1840", nil, "€620.00", false),
            ("Total", "01840", nil, "€620.00", false),
            ("Account ID", "1840", nil, "€620.00", false),
        ] as [(String, String, Double?, String, Bool)] {
            let headings = ["Invoice ID", "Vendor", header]
            let rows = [["INV-204", "Alder Studio", "€1,840.00"], ["INV-205", "Fern Press", other]]
            let source = Memory(TableState(documentID: "Payables", sheet: "P", table: "Invoices", headers: headings, rows: rows))
            let log = Memory(TableState(documentID: "Payables", sheet: "P", table: "Log", headers: headings, rows: [blank, blank]))
            let engine = TableBatch(table: log, source: source, key: "Invoice ID", today: { "today" })
            _ = await engine.observe()
            log.state.rows[0] = ["INV-204", "Alder Studio", typed]
            if let raw { log.state.numbers = [0: [nil, nil, raw]] }
            let offer = await engine.observe()
            XCTAssertEqual(offer != nil, expected, "\(header) \(typed) \(other)")
            if let offer {
                XCTAssertEqual(offer.preview.rows.first?.values, rows[1])
                let done = await engine.approve(offer.id)
                XCTAssertEqual(done?.phase, .done)
                XCTAssertEqual(log.state.rows[0][2], typed)
                XCTAssertEqual(log.state.rows[1][2], other)
            }
        }
        XCTAssertFalse(CellAmount.matches("€1,840.00", nil, "1840", 1840))
        XCTAssertFalse(CellAmount.matchesExample("€1,840.00", nil, "1840", 1840))
    }

    func testFreshCopyOffersTheSameRoutineButNeverWritesWithoutApproval() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let book = SavedRoutineBook(url: file)
        let log = table("Log", [invoices[0], blank, blank, blank])
        let first = batch(book, log)
        let prepared = await first.prepare()
        let shown = try XCTUnwrap(prepared)
        XCTAssertTrue(book.confirm("Always skip Acme", scope: .routine, for: shown))
        let narrowed = await first.applyLimit(shown.id)
        let done = await first.approve(try XCTUnwrap(narrowed).id)
        XCTAssertTrue(book.save(try XCTUnwrap(done?.candidate), name: "Weekly invoices"))
        let restarted = SavedRoutineBook(url: file)
        let routine = try XCTUnwrap(restarted.all.first)
        let fresh = "/tmp/Payables copy.numbers"
        let source = Memory(TableState(documentID: fresh, sheet: "Work", table: "Invoices",
                                       headers: headers, rows: invoices))
        let target = Memory(TableState(documentID: fresh, sheet: "Work", table: "Log",
                                       headers: headers, rows: Array(repeating: blank, count: 4)))
        func watch() -> TableBatch {
            TableBatch(table: target, source: source, key: "Invoice", savedRoutines: restarted,
                       discoverSavedKey: true, today: { "today" })
        }
        let original = target.state
        let passive = batch(restarted, target, source: source)
        let explicit = await passive.observe()
        XCTAssertNil(explicit)
        let engine = watch()
        let offered = await engine.observe()
        let review = try XCTUnwrap(offered)
        XCTAssertTrue(review.isRoutineCopy)
        XCTAssertEqual(review.fromRoutine, routine.name)
        XCTAssertEqual(review.skippedSummary, "1 skipped · Acme")
        XCTAssertTrue(review.preview.destination.contains(fresh))
        XCTAssertEqual(target.state, original)
        XCTAssertTrue(restarted.setCopies(routine.id, allowed: false))
        let revoked = await engine.approve(review.id)
        XCTAssertNil(revoked)
        let noCopy = await watch().observe()
        XCTAssertNil(noCopy)
        XCTAssertFalse(try XCTUnwrap(SavedRoutineBook(url: file).all.first).allowsCopies)
        XCTAssertTrue(restarted.setCopies(routine.id, allowed: true))
        let active = watch()
        let newOffer = await active.observe()
        let id = try XCTUnwrap(newOffer).id
        let result = await active.approve(id)
        XCTAssertEqual(result?.phase, .done)
        XCTAssertEqual(target.state.rows, [invoices[0], invoices[2], invoices[3], blank])
        let undo = await active.undo(id)
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(target.state, original)
    }

    func testCopyRefusesDifferentHeadersSheetsExistingDataAndAmbiguousNames() async throws {
        let book = SavedRoutineBook(url: nil)
        func make(_ file: String, _ target: Bool, sheet: String = "Work",
                  columns: [String]? = nil, existing: Bool = false) -> Memory {
            let rows = existing ? [invoices[0], blank, blank, blank] : [blank, blank, blank, blank]
            return Memory(TableState(documentID: "/tmp/\(file).numbers", sheet: sheet,
                                     table: target ? "Log" : "Invoices", headers: columns ?? headers,
                                     rows: target ? rows : invoices))
        }
        func teach(_ file: String) async throws {
            let first = batch(book, make(file, true, existing: true), source: make(file, false))
            let prepared = await first.prepare()
            let done = await first.approve(try XCTUnwrap(prepared).id)
            XCTAssertTrue(book.save(try XCTUnwrap(done?.candidate), name: file))
        }
        func watch(_ from: Memory, _ to: Memory) -> TableBatch {
            TableBatch(table: to, source: from, key: "Invoice", savedRoutines: book,
                       discoverSavedKey: true, today: { "today" })
        }
        try await teach("First")
        for (from, to) in [
            (make("Next", false), make("Other", true)),
            (make("Next", false, sheet: "Other"), make("Next", true, sheet: "Other")),
            (make("Next", false, columns: headers.reversed()), make("Next", true)),
            (make("Next", false), make("Next", true, columns: headers.reversed())),
            (make("Next", false), make("Next", true, existing: true))
        ] {
            let invalid = await watch(from, to).observe()
            XCTAssertNil(invalid)
        }
        try await teach("Second")
        let ambiguous = watch(make("Next", false), make("Next", true))
        let none = await ambiguous.observe()
        let ask = await ambiguous.nothingLeftSummary
        XCTAssertNil(none)
        XCTAssertNotNil(ask)
        let again = await ambiguous.observe()
        let quiet = await ambiguous.nothingLeftSummary
        XCTAssertNil(again)
        XCTAssertNil(quiet)
        let bound = watch(make("First", false), make("First", true))
        let exact = await bound.observe()
        XCTAssertEqual(exact?.fromRoutine, "First")
        XCTAssertEqual(exact?.isRoutineCopy, false)
    }

    func testSpokenNamesUseTheTaskOrDestinationWithoutSchemaDetails() async throws {
        for (destination, expected) in [("Invoice Log", "Log invoices"), ("Weekly ledger", "Weekly ledger")] {
            let engine = batch(SavedRoutineBook(url: nil), table(destination, [invoices[0], blank, blank, blank]))
            let preview = await engine.prepare()
            let done = await engine.approve(try XCTUnwrap(preview).id)
            let candidate = try XCTUnwrap(done?.candidate)
            XCTAssertEqual(candidate.suggestedName, expected)
            XCTAssertEqual(candidate.key, "Invoice")
            XCTAssertEqual(candidate.table, destination)
        }
    }
}
