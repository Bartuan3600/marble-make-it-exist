import XCTest
import PipCore
@testable import Pip

/// Exercise the real speech callbacks, controller, review IDs, row checks, local book and
/// Undo without a microphone, Numbers, application activation or persistent user data.
@MainActor
final class VoiceRoutineTests: XCTestCase {
    final class Speech: LocalVoice {
        var isAvailable: Bool { true }
        private(set) var reply: (@MainActor @Sendable (String?) -> Void)?
        func speak(_ cue: OfferCue) {}
        func begin(_ result: @escaping @MainActor @Sendable (String?) -> Void) -> Bool {
            reply = result
            return true
        }
        func end() {}
        func cancel() { reply = nil }
        func say(_ text: String) throws { try XCTUnwrap(reply)(text) }
    }

    private func waitFor(_ check: () -> Bool) async throws {
        for _ in 0..<500 {
            if check() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PromptWait.timeout
    }
    private enum PromptWait: Error { case timeout }

    private func table(_ name: String, _ rows: [[String]]) -> MemoryTable {
        MemoryTable(TableState(documentID: "/Demo/Voice.numbers", sheet: "Invoices", table: name,
                               headers: ["Invoice", "Vendor", "Amount"], rows: rows))
    }

    func testSpokenRuleSaveAndNextOffer() async throws {
        let voice = Speech(), book = SavedRoutineBook(url: nil)
        let controller = TableRoutine()
        controller.savedRoutines = book
        controller.bringFront = { true }
        controller.input = OfferInput(voice: voice)
        controller.input?.listenAfterOffers = true
        var look: PillLook?
        controller.onChange = { next, _ in look = next }
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"], ["INV-3", "Orchid", "300"]]
        let source = table("Inbox", invoices)
        let empty = Array(repeating: ["", "", ""], count: 4)
        let log = table("Log", empty)
        let batch = TableBatch(table: log, source: source, key: "Invoice", savedRoutines: book)
        _ = await batch.observe()
        log.type(row: 0, invoices[0])
        let first = await batch.observe()
        controller.offer(try XCTUnwrap(first), from: batch)
        XCTAssertTrue(controller.input?.status.listening == true)
        XCTAssertNil(controller.input?.status.listenEndsAt)
        XCTAssertFalse(controller.isTalking)
        try voice.say("Yes, but always skip Acme")
        try await waitFor { look?.pendingRule != nil }
        XCTAssertEqual(look?.confirmRuleAndRun, true)
        XCTAssertTrue(book.unsaved.isEmpty)
        XCTAssertEqual(log.snapshot.rows[1], empty[1])
        try voice.say("Yes")
        XCTAssertEqual(controller.stage, .review, "Hands-free approval must wait for quiet")
        try await waitFor { controller.stage == .result }
        XCTAssertEqual(log.snapshot.rows, [invoices[0], invoices[2], empty[2], empty[3]])
        XCTAssertTrue(look?.skippedSummary?.contains("Acme") == true)
        XCTAssertNotNil(look?.saveRoutineName)
        XCTAssertTrue(controller.input?.status.listening == true)
        controller.hover(true)
        controller.hover(false)
        try await Task.sleep(for: .seconds(TableRoutine.noteSeconds + 0.1))
        XCTAssertNotNil(controller.candidate)
        try voice.say("Save this as weekly invoices")
        XCTAssertEqual(book.all.first?.name, "weekly invoices")
        XCTAssertEqual(book.all.first?.rules.map { $0.lowercased() }, ["always skip acme"])
        XCTAssertNil(controller.candidate)
        XCTAssertNil(voice.reply)
        XCTAssertEqual(look?.accessory, .undo)
        controller.undo()
        try await waitFor { controller.kept?.undone == true }
        XCTAssertEqual(log.snapshot.rows, [invoices[0]] + Array(empty.dropFirst()))

        let fresh = table("Log", empty)
        let next = TableBatch(table: fresh, source: source, key: "Invoice", savedRoutines: book)
        let offered = await next.observe()
        XCTAssertEqual(offered?.fromRoutine, "weekly invoices")
        XCTAssertEqual(offered?.preview.rows.map(\.caseID), ["INV-1", "INV-3"])
        XCTAssertEqual(fresh.snapshot.rows, empty)
        let names = (0..<10).map { "Other \($0)" } + ["Inbox", "Log"]
        let place = TablePlace(path: "/Demo/Voice.numbers", sheet: "Invoices", tables: names)
        XCTAssertEqual(NumbersSource.bindings(at: place, saved: book.all), book.all)
        let different = TablePlace(path: place.path, sheet: "Archive", tables: names)
        XCTAssertTrue(NumbersSource.bindings(at: different, saved: book.all).isEmpty)
    }

    func testDecliningRuleRestoresReviewWithoutSavingOrWriting() async throws {
        let voice = Speech(), book = SavedRoutineBook(url: nil)
        let controller = TableRoutine()
        controller.savedRoutines = book
        controller.bringFront = { true }
        controller.input = OfferInput(voice: voice)
        controller.input?.listenAfterOffers = true
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"], ["INV-3", "Orchid", "300"]]
        let source = table("Inbox", invoices)
        let log = table("Log", Array(repeating: ["", "", ""], count: 4))
        let batch = TableBatch(table: log, source: source, key: "Invoice", savedRoutines: book)
        _ = await batch.observe()
        log.type(row: 0, invoices[0])
        let before = log.snapshot
        let first = await batch.observe()
        controller.offer(try XCTUnwrap(first), from: batch)
        try voice.say("Always skip Acme everywhere")
        try await waitFor { controller.hasRoutinePrompt }
        XCTAssertEqual(controller.latest?.run.preview.rows.count, 1)
        try voice.say("No")
        try await waitFor { controller.canObserve && !controller.hasRoutinePrompt }
        XCTAssertEqual(controller.latest?.run.preview.rows.count, 2)
        XCTAssertTrue(book.everywhere.isEmpty)
        XCTAssertEqual(log.snapshot, before)
        // A standalone rule never implies permission to fill the remaining rows.
        try voice.say("Always skip Acme everywhere")
        try await waitFor { controller.hasRoutinePrompt }
        try voice.say("Yes")
        try await waitFor { controller.canObserve && !controller.hasRoutinePrompt }
        XCTAssertEqual(controller.stage, .review)
        XCTAssertEqual(controller.latest?.run.preview.rows.count, 1)
        XCTAssertEqual(book.everywhere, ["Always skip Acme"])
        XCTAssertEqual(log.snapshot, before)
        controller.withdraw()
        XCTAssertNil(voice.reply)
    }

    func testLeavingNumbersCutsOffLateSpeechButKeepsUndo() async throws {
        let voice = Speech(), book = SavedRoutineBook(url: nil)
        let controller = TableRoutine()
        controller.savedRoutines = book
        controller.bringFront = { true }
        controller.input = OfferInput(voice: voice)
        controller.input?.listenAfterOffers = true
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"]]
        let source = table("Inbox", invoices)
        let log = table("Log", Array(repeating: ["", "", ""], count: 3))
        let batch = TableBatch(table: log, source: source, key: "Invoice", savedRoutines: book)
        _ = await batch.observe()
        log.type(row: 0, invoices[0])
        let first = await batch.observe()
        let review = try XCTUnwrap(first)
        controller.canListen = { false }
        controller.offer(review, from: batch)
        XCTAssertNil(voice.reply)
        XCTAssertFalse(controller.input?.canResumeListening() ?? true)
        controller.canListen = { true }
        controller.returnedToVoiceWindow()
        XCTAssertTrue(controller.input?.canResumeListening() == true)
        let staleYes = try XCTUnwrap(voice.reply)
        controller.leftVoiceWindow()
        XCTAssertNil(voice.reply)
        staleYes("Yes")
        XCTAssertEqual(controller.stage, .review)
        controller.returnedToVoiceWindow()
        XCTAssertTrue(controller.input?.status.listening == true)
        try voice.say("Yes")
        XCTAssertEqual(controller.stage, .review, "Hands-free approval must wait for quiet")
        try await waitFor { controller.stage == .result }
        let staleSave = try XCTUnwrap(voice.reply)
        controller.leftVoiceWindow()
        XCTAssertNil(voice.reply)
        XCTAssertFalse(controller.input?.canResumeListening() ?? true)
        staleSave("Save as repeat invoices")
        XCTAssertTrue(book.all.isEmpty)
        controller.undo()
        try await waitFor { controller.kept?.undone == true }
        XCTAssertEqual(log.snapshot.rows[1], ["", "", ""])
    }

    func testCloseWhileConfirmingIsNotSpokenNo() async throws {
        let voice = Speech(), book = SavedRoutineBook(url: nil)
        let controller = TableRoutine()
        controller.savedRoutines = book
        controller.input = OfferInput(voice: voice)
        controller.input?.listenAfterOffers = true
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"], ["INV-3", "Orchid", "300"]]
        let source = table("Inbox", invoices)
        let log = table("Log", Array(repeating: ["", "", ""], count: 4))
        let batch = TableBatch(table: log, source: source, key: "Invoice", savedRoutines: book)
        _ = await batch.observe()
        log.type(row: 0, invoices[0])
        let first = await batch.observe()
        controller.offer(try XCTUnwrap(first), from: batch)
        try voice.say("Always skip Acme")
        try await waitFor { controller.hasRoutinePrompt }
        let stale = try XCTUnwrap(voice.reply)
        controller.waveOff()
        XCTAssertNil(voice.reply)
        controller.returnedToVoiceWindow()
        stale("Yes")
        try await waitFor { controller.stage == .note || controller.stage == .off }
        XCTAssertNil(voice.reply)
        XCTAssertTrue(book.unsaved.isEmpty)
        XCTAssertEqual(log.snapshot.rows[1], ["", "", ""])
    }

    func testTransientLimitAndSaveDeclineLeaveUndoAvailable() async throws {
        let voice = Speech(), book = SavedRoutineBook(url: nil)
        let controller = TableRoutine()
        controller.savedRoutines = book
        controller.bringFront = { true }
        controller.input = OfferInput(voice: voice)
        controller.input?.listenAfterOffers = true
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"], ["INV-3", "Orchid", "300"]]
        let source = table("Inbox", invoices)
        let log = table("Log", Array(repeating: ["", "", ""], count: 4))
        let batch = TableBatch(table: log, source: source, key: "Invoice", savedRoutines: book)
        _ = await batch.observe()
        log.type(row: 0, invoices[0])
        let first = await batch.observe()
        controller.offer(try XCTUnwrap(first), from: batch)
        try voice.say("Skip invoices over 250")
        try await waitFor { controller.latest?.run.preview.rows.count == 1 }
        XCTAssertTrue(book.unsaved.isEmpty && book.everywhere.isEmpty)
        XCTAssertEqual(controller.latest?.run.preview.rows.first?.caseID, "INV-2")
        controller.accept()
        try await waitFor { controller.candidate != nil }
        try voice.say("No")
        XCTAssertNil(voice.reply)
        XCTAssertNil(controller.candidate)
        XCTAssertTrue(book.all.isEmpty)
        XCTAssertEqual(controller.stage, .result)
        controller.undo()
        try await waitFor { controller.kept?.undone == true }
        XCTAssertEqual(log.snapshot.rows[1], ["", "", ""])
        let other = TableBatch(table: log, source: source, key: "Invoice", savedRoutines: book)
        let review = await other.prepare()
        XCTAssertEqual(review?.preview.rows.count, 2)
    }

    func testSavedWatcherDeliversArrivalDuringReceiptButDoesNotReofferUndo() async throws {
        let book = SavedRoutineBook(url: nil)
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"]]
        let source = table("Inbox", invoices)
        let log = table("Log", Array(repeating: ["", "", ""], count: 5))
        log.type(row: 0, invoices[0])
        let seed = TableBatch(table: log, source: source, key: "Invoice", savedRoutines: book)
        let prepared = await seed.prepare()
        let completed = await seed.approve(try XCTUnwrap(prepared).id)
        XCTAssertTrue(book.save(try XCTUnwrap(completed?.candidate), name: "Weekly"))

        let place = TablePlace(path: "/Demo/Voice.numbers", sheet: "Invoices", tables: ["Inbox", "Log"])
        let controller = TableRoutine()
        controller.savedRoutines = book
        controller.bringFront = { true }
        let watcher = TableWatcher(source: TableSource(isActive: { true }, locate: { place }, pairs: { _ in
            [TablePair(source: source, table: log, key: "Invoice")]
        }), trail: ActivityTrail(), routine: controller, limit: { nil }, names: { [] }, isOff: { _ in false })
        source.type(row: 1, ["INV-3", "Elm", "350"])
        watcher.start()
        defer { watcher.stop() }
        try await waitFor { controller.reviewID != nil }
        controller.accept()
        try await waitFor { controller.stage == .result }
        source.type(row: 1, ["INV-4", "Alder", "400"])
        controller.waveOff()
        try await waitFor { controller.reviewID != nil }
        XCTAssertEqual(controller.latest?.run.preview.rows.map(\.caseID), ["INV-4"])
        controller.accept()
        try await waitFor { controller.stage == .result }
        controller.undo()
        try await waitFor { controller.kept?.undone == true }
        controller.waveOff()
        try await Task.sleep(for: .seconds(TableWatcher.interval * 1.5))
        XCTAssertNil(controller.reviewID)
        XCTAssertEqual(log.snapshot.rows[3], ["", "", ""])
    }

    /// While "Save as …?" is up, the yes key saves (never a treat), also when another document's
    /// routine already has the name Eti would suggest. The treat is the yes key's job only after that.
    func testYesKeySavesWhileSaveCardIsUpEvenWhenTheSuggestedNameIsTaken() async throws {
        let book = SavedRoutineBook(url: nil)
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"]]
        func elsewhere(_ name: String, _ rows: [[String]]) -> MemoryTable {
            MemoryTable(TableState(documentID: "/Demo/Other.numbers", sheet: "Invoices", table: name,
                                   headers: ["Invoice", "Vendor", "Amount"], rows: rows))
        }
        let oldLog = elsewhere("Log", Array(repeating: ["", "", ""], count: 3))
        oldLog.type(row: 0, invoices[0])
        let seed = TableBatch(table: oldLog, source: elsewhere("Inbox", invoices), key: "Invoice", savedRoutines: book)
        let prepared = await seed.prepare()
        let completed = await seed.approve(try XCTUnwrap(prepared).id)
        let taken = try XCTUnwrap(completed?.candidate)
        XCTAssertTrue(book.save(taken, name: taken.suggestedName))

        let controller = TableRoutine()
        controller.savedRoutines = book
        controller.bringFront = { true }
        var shown: PillLook?
        controller.onChange = { look, _ in shown = look }
        let log = table("Log", Array(repeating: ["", "", ""], count: 3))
        let batch = TableBatch(table: log, source: table("Inbox", invoices), key: "Invoice", savedRoutines: book)
        _ = await batch.observe()
        log.type(row: 0, invoices[0])
        let first = await batch.observe()
        controller.offer(try XCTUnwrap(first), from: batch)
        controller.accept()
        try await waitFor { controller.candidate != nil }
        XCTAssertFalse(controller.takesTreat)
        XCTAssertEqual(shown?.saveRoutineName, taken.suggestedName + " 2")
        // The yes key: a treat only until the pill asks. With the question up it is Save.
        XCTAssertTrue(TableRoutine.yesKeyIsTreat(takesTreat: controller.takesTreat, saveWaits: true, asked: false))
        XCTAssertFalse(TableRoutine.yesKeyIsTreat(takesTreat: controller.takesTreat, saveWaits: true, asked: true))
        XCTAssertFalse(TableRoutine.yesKeyIsTreat(takesTreat: true, saveWaits: true, asked: true))
        // No card for the question: it is on the pill. Nothing heard, so no card at all.
        XCTAssertNil(shown?.prompt)
        controller.accept()                              // the yes key
        XCTAssertNil(controller.candidate)
        XCTAssertEqual(book.all.map(\.name), [taken.suggestedName + " 2", taken.suggestedName])
        XCTAssertEqual(controller.stage, .result)
        XCTAssertTrue(controller.takesTreat)
    }

    /// One finished run with something to save, the mic on. `asked`: does the pill show the question yet?
    private func finishedRun(asked: Bool, book: SavedRoutineBook, voice: Speech) async throws -> TableRoutine {
        let controller = TableRoutine()
        controller.savedRoutines = book
        controller.bringFront = { true }
        controller.input = OfferInput(voice: voice)
        controller.input?.listenAfterOffers = true
        controller.saveAsked = { asked }
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"]]
        let log = table("Log", Array(repeating: ["", "", ""], count: 3))
        let batch = TableBatch(table: log, source: table("Inbox", invoices), key: "Invoice", savedRoutines: book)
        _ = await batch.observe()
        log.type(row: 0, invoices[0])
        let first = await batch.observe()
        controller.offer(try XCTUnwrap(first), from: batch)
        controller.accept()
        try await waitFor { controller.candidate != nil }
        return controller
    }

    /// The result stands alone first. Until the pill asks, a spoken "save" saves nothing.
    func testVoiceCannotSaveBeforeTheQuestionIsOnThePill() async throws {
        let voice = Speech(), book = SavedRoutineBook(url: nil)
        let controller = try await finishedRun(asked: false, book: book, voice: voice)
        try voice.say("Save this as weekly invoices")
        XCTAssertTrue(book.all.isEmpty)
        XCTAssertNotNil(controller.candidate)
        try voice.say("Yes")
        XCTAssertTrue(book.all.isEmpty)
        controller.saveAsked = { true }
        try voice.say("Save this as weekly invoices")
        XCTAssertEqual(book.all.map(\.name), ["weekly invoices"])
        XCTAssertNil(controller.candidate)
    }

    /// Esc before the question is on the pill closes the result. On the question it is Not now: the result stays.
    func testEscapeDeclinesOnlyAQuestionThatIsOnThePill() async throws {
        let book = SavedRoutineBook(url: nil)
        let early = try await finishedRun(asked: false, book: book, voice: Speech())
        early.escape()
        XCTAssertFalse(early.isOnScreen)
        let asked = try await finishedRun(asked: true, book: book, voice: Speech())
        asked.escape()
        XCTAssertEqual(asked.stage, .result)
        XCTAssertNil(asked.candidate)
        XCTAssertTrue(book.all.isEmpty)
    }

    /// "Already saved" is decided by the tables, not by the name: the same place is held, the same
    /// table names in another document are not (those get the "… 2" name instead).
    /// The finish-time guard uses this check. The engine ends a review when the book changes under
    /// it, so that guard is a second layer and is not reached here.
    func testBookHoldsTheSameTablesButNotTheSameNamesElsewhere() async throws {
        let book = SavedRoutineBook(url: nil)
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"]]
        func candidate(in document: String) async throws -> RoutineCandidate {
            func at(_ name: String, _ rows: [[String]]) -> MemoryTable {
                MemoryTable(TableState(documentID: document, sheet: "Invoices", table: name,
                                       headers: ["Invoice", "Vendor", "Amount"], rows: rows))
            }
            let log = at("Log", Array(repeating: ["", "", ""], count: 3))
            log.type(row: 0, invoices[0])
            let seed = TableBatch(table: log, source: at("Inbox", invoices), key: "Invoice",
                                  savedRoutines: SavedRoutineBook(url: nil))
            let prepared = await seed.prepare()
            let completed = await seed.approve(try XCTUnwrap(prepared).id)
            return try XCTUnwrap(completed?.candidate)
        }
        let here = try await candidate(in: "/Demo/Voice.numbers")
        let again = try await candidate(in: "/Demo/Voice.numbers")
        let elsewhere = try await candidate(in: "/Demo/Other.numbers")
        XCTAssertFalse(TableRoutine.bookHolds(here, in: book))
        XCTAssertTrue(book.save(here, name: "Weekly"))
        XCTAssertTrue(TableRoutine.bookHolds(again, in: book))
        XCTAssertFalse(book.save(again, name: "Another name"))          // the book agrees: held
        XCTAssertFalse(TableRoutine.bookHolds(elsewhere, in: book))
        XCTAssertEqual(elsewhere.suggestedName, here.suggestedName)
    }

    /// Only words Eti acts on are shown and answered. The save question's name is cut at the end.
    func testNearbySpeechIsIgnoredAndLongNamesAreCut() async throws {
        XCTAssertTrue(PillLook.isCommand("Yes, but only over 100 euros"))
        XCTAssertTrue(PillLook.isCommand("call it invoice log"))
        XCTAssertTrue(PillLook.isCommand("Not now."))
        XCTAssertFalse(PillLook.isCommand("Imagine if we"))
        XCTAssertFalse(PillLook.isCommand("I know nothing about it"))   // "no" only as a word of its own
        XCTAssertEqual(PillLook.shortName("Invoices to Invoice Log by Invoice ID"), "Invoices to Invoice Log…")
        XCTAssertEqual(PillLook.shortName("Log invoices"), "Log invoices")

        let voice = Speech(), book = SavedRoutineBook(url: nil)
        let controller = try await finishedRun(asked: true, book: book, voice: voice)
        try voice.say("Imagine if we")
        XCTAssertNotNil(controller.candidate)
        XCTAssertTrue(book.all.isEmpty)
        XCTAssertEqual(controller.stage, .result)
    }
}
