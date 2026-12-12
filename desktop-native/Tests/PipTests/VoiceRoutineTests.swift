import XCTest
import PipCore
@testable import Pip

/// Exercise the real speech callbacks, controller, review IDs, row checks, local book and
/// Undo without a microphone, Numbers, application activation or persistent user data.
@MainActor
final class VoiceRoutineTests: XCTestCase {
    final class Speech: LocalVoice {
        var isAvailable = true
        private(set) var sessions = 0
        private(set) var reply: (@MainActor @Sendable (String?) -> Void)?
        func speak(_ cue: OfferCue) {}
        func begin(_ result: @escaping @MainActor @Sendable (String?) -> Void) -> Bool {
            sessions += 1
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

    func testHandEntered1840ReplacesFourRowOfferAndRejectsItsOldApproval() async throws {
        let invoices = [["INV-204", "Alder Studio", "€1,840.00"], ["INV-205", "Fern Press", "€620.00"],
                        ["INV-206", "Orchid", "€365.00"], ["INV-207", "Birch", "€415.00"]]
        let source = table("Inbox", invoices)
        let empty = ["", "", ""]
        let log = table("Log", Array(repeating: empty, count: 4))
        let columns = source.snapshot.headers.map { TablePreview.Column(source: $0, destination: $0) }
        let batch = TableBatch(table: log, source: source, key: "Invoice", mapping: columns)
        let controller = TableRoutine()
        let initial = await batch.observe()
        let four = try XCTUnwrap(initial)
        controller.offer(four, from: batch)
        XCTAssertEqual(controller.latest?.run.preview.rows.count, 4)
        let typed = ["INV-204", "Alder Studio", "1840"]
        log.type(row: 0, typed)
        await controller.refreshReview(isOff: { _ in false })
        let three = try XCTUnwrap(controller.latest?.run)
        XCTAssertNotEqual(three.id, four.id)
        XCTAssertEqual(three.preview.rows.map(\.caseID), ["INV-205", "INV-206", "INV-207"])
        XCTAssertTrue(three.preview.leftOut.isEmpty)
        let stale = await batch.approve(four.id)
        XCTAssertNil(stale)
        XCTAssertEqual(log.snapshot.rows, [typed, empty, empty, empty])
        await controller.refreshReview(isOff: { _ in false })
        XCTAssertEqual(controller.reviewID, three.id)
        controller.withdraw()
    }

    /// "Log these, but leave out Meridian": the card must show the rows the yes is for, also when
    /// Eti has no microphone access and only the window's text field was used.
    func testTypedChangeReachesTheCardBeforeTheYes() async throws {
        let source = table("Inbox", [["COM-1101", "Nordlicht", "€1,240.00"], ["COM-1102", "Alpenrose", "€860.50"],
                                     ["COM-1103", "Hafenblick", "€2,315.00"], ["COM-1104", "Meridian", "€640.00"]])
        let log = table("Log", Array(repeating: ["", "", ""], count: 5))
        let columns = source.snapshot.headers.map { TablePreview.Column(source: $0, destination: $0) }
        let batch = TableBatch(table: log, source: source, key: "Invoice", mapping: columns)
        let controller = TableRoutine()
        let voice = Speech()
        voice.isAvailable = false
        controller.input = OfferInput(voice: voice)
        var look: PillLook?
        controller.onChange = { next, _ in look = next }
        let review = await batch.observe()
        controller.offer(try XCTUnwrap(review), from: batch)
        XCTAssertEqual(look?.routine?.items.count, 4)
        controller.change("leave out Meridian")
        try await waitFor { controller.latest?.run.preview.rows.count == 3 }
        try await waitFor { look?.routine?.items.count == 3 }
        XCTAssertEqual(look?.routine?.items.contains { $0.id.contains("COM-1104") }, false)
        XCTAssertTrue(log.snapshot.rows.allSatisfy { $0 == ["", "", ""] })
        controller.withdraw()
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

    func testSpokenNamesUseTheParserEvenWithoutAKeywordOnTheCard() async throws {
        let voice = Speech(), book = SavedRoutineBook(url: nil)
        let controller = try await finishedRun(asked: false, book: book, voice: voice)
        try voice.say("Name this early")
        XCTAssertTrue(book.all.isEmpty)
        controller.saveAsked = { true }
        try voice.say("Call John")
        try voice.say("Name three cities")
        XCTAssertTrue(book.all.isEmpty)
        XCTAssertNotNil(controller.candidate)
        try voice.say("Call this weekly invoices")
        XCTAssertEqual(book.all.map(\.name), ["weekly invoices"])
        XCTAssertNil(controller.candidate)
    }

    func testExplicitShortTableApprovalsSurviveNearbySpeechFilter() async throws {
        for answer in ["ja", "go"] {
            let voice = Speech(), book = SavedRoutineBook(url: nil)
            let controller = try await finishedRun(asked: true, book: book, voice: voice)
            try voice.say(answer)
            try await waitFor { controller.candidate == nil }
            XCTAssertEqual(book.all.count, 1, answer)
        }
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

    func testFreshCopyOffersTheSavedNameAndCurrentFileBeforeAnyWrite() async throws {
        let book = SavedRoutineBook(url: nil)
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"]]
        let source = table("Inbox", invoices)
        let log = table("Log", Array(repeating: ["", "", ""], count: 4))
        log.type(row: 0, invoices[0])
        let first = TableBatch(table: log, source: source, key: "Invoice", savedRoutines: book)
        let review = await first.prepare()
        let completed = await first.approve(try XCTUnwrap(review).id)
        XCTAssertTrue(book.save(try XCTUnwrap(completed?.candidate), name: "Weekly invoices"))
        let place = TablePlace(path: "/Demo/Friday copy.numbers", sheet: "Invoices",
                               tables: (0..<10).map { "Other \($0)" } + ["Inbox", "Log"])
        let headers = ["Invoice", "Vendor", "Amount"]
        let incoming = MemoryTable(TableState(documentID: place.path, sheet: place.sheet, table: "Inbox",
                                               headers: headers, rows: [["INV-3", "Orchid", "300"]]))
        let blank = Array(repeating: ["", "", ""], count: 4)
        let fresh = MemoryTable(TableState(documentID: place.path, sheet: place.sheet, table: "Log",
                                           headers: headers, rows: blank))
        let controller = TableRoutine()
        controller.savedRoutines = book
        var face: PillLook?
        controller.onChange = { next, _ in face = next }
        let sourceAdapter = TableSource(isActive: { true }, locate: { place }, pairs: { _ in [] },
                                        matchingPairs: { visible, saved in
            NumbersSource.bindings(at: visible, saved: saved).map {
                TablePair(source: incoming, table: fresh, key: $0.key)
            }
        })
        let watcher = TableWatcher(source: sourceAdapter, trail: ActivityTrail(), routine: controller,
                                   limit: { nil }, names: { [] }, isOff: { _ in false })
        watcher.start()
        defer { watcher.stop() }
        try await waitFor { controller.reviewID != nil }
        XCTAssertEqual(face?.fromRoutine, "Weekly invoices")
        XCTAssertEqual(face?.routineNotice, "Friday copy.numbers › Invoices › Log")
        XCTAssertEqual(controller.latest?.run.preview.rows.map(\.caseID), ["INV-3"])
        XCTAssertEqual(fresh.snapshot.rows, blank)
        XCTAssertTrue(book.setCopies(try XCTUnwrap(book.all.first).id, allowed: false))
        XCTAssertTrue(NumbersSource.bindings(at: place, saved: book.all).isEmpty)
        let offered = try XCTUnwrap(controller.reviewID)
        let stale = await controller.batch?.approve(offered)
        XCTAssertNil(stale)
        XCTAssertEqual(fresh.snapshot.rows, blank)
    }

    func testDiscoveryChoosesFullExampleInEitherOrderAndRejectsAmbiguousDirection() async {
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"], ["INV-3", "Orchid", "300"]]
        let source = table("Inbox", invoices).snapshot
        let full = table("Log", [invoices[0]]).snapshot
        let unrelated = table("Other", [["INV-9", "Nord", "900"]]).snapshot
        let multiple = table("Another log", [invoices[1]]).snapshot
        let a = (source.table, source), b = (full.table, full)
        for entries in [[a, b], [b, a]] {
            let pair = NumbersSource.choose(entries)
            XCTAssertEqual(pair.count, 1)
            XCTAssertEqual(pair.first?.source, "Inbox")
            XCTAssertEqual(pair.first?.table, "Log")
        }
        XCTAssertTrue(NumbersSource.choose([a, (unrelated.table, unrelated)]).isEmpty)
        XCTAssertTrue(NumbersSource.choose([a, b, (multiple.table, multiple)]).isEmpty)
        let partial = table("Log", [["INV-1", "", ""]]).snapshot
        XCTAssertEqual(NumbersSource.choose([a, (partial.table, partial)]).first?.table, "Log")
        let sparse = table("Log", [["", "", ""], invoices[0]]).snapshot
        XCTAssertEqual(NumbersSource.choose([a, (sparse.table, sparse)]).first?.table, "Log")
    }

    func testWatcherKeepsOneVoiceSessionAcrossUnchangedTicks() async throws {
        let controller = TableRoutine(), voice = Speech()
        controller.input = OfferInput(voice: voice)
        controller.input?.listenAfterOffers = true
        let invoices = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"]]
        let source = table("Inbox", invoices)
        let log = table("Log", [invoices[0], ["", "", ""]])
        let place = TablePlace(path: "/Demo/Voice.numbers", sheet: "Invoices", tables: ["Inbox", "Log"])
        let adapter = TableSource(isActive: { true }, locate: { place }, pairs: { _ in
            [TablePair(source: source, table: log, key: "Invoice", demonstratedFull: true)]
        })
        let watcher = TableWatcher(source: adapter, trail: ActivityTrail(), routine: controller,
                                   limit: { nil }, names: { [] }, isOff: { _ in false })
        watcher.start()
        defer { watcher.stop() }
        try await waitFor { controller.reviewID != nil }
        let id = controller.reviewID
        try await Task.sleep(for: .seconds(TableWatcher.interval * 2.2))
        XCTAssertEqual(controller.reviewID, id)
        XCTAssertEqual(voice.sessions, 1)
        XCTAssertTrue(controller.input?.status.listening == true)
        XCTAssertEqual(log.snapshot.rows[1], ["", "", ""])
    }
}

extension VoiceRoutineTests {
    func testAutomaticOfferNeedsForegroundAndNeverActivatesNumbers() async throws {
        let book = SavedRoutineBook(url: nil)
        let rows = [["INV-1", "Birch", "100"], ["INV-2", "Acme", "200"]]
        let source = table("Inbox", rows)
        let blank = ["", "", ""]
        func batch(_ log: MemoryTable) -> TableBatch {
            TableBatch(table: log, source: source, key: "Invoice", savedRoutines: book)
        }
        let seed = batch(table("Log", [rows[0], blank]))
        let review = await seed.prepare()
        let done = await seed.approve(try XCTUnwrap(review).id)
        XCTAssertTrue(book.save(try XCTUnwrap(done?.candidate), name: "Weekly"))
        let saved = try XCTUnwrap(book.all.first)
        for i in 1...3 { XCTAssertTrue(book.recordVerified(saved.id, runID: "test-\(i)")) }
        for front in [false, true] {
            let log = table("Log", [blank, blank])
            let engine = batch(log)
            let initial = await engine.observe()
            let offer = try XCTUnwrap(initial)
            XCTAssertTrue(offer.automaticEligible)
            let controller = TableRoutine()
            controller.savedRoutines = book
            controller.numbersInFront = { front }
            var activations = 0, reloads = 0
            controller.bringFront = { activations += 1; return true }
            controller.onRoutinesChanged = { reloads += 1 }
            controller.offer(offer, from: engine)
            if !front {
                controller.numbersInFront = { true }
                controller.offer(offer, from: engine)
                XCTAssertEqual(controller.stage, .review)
                XCTAssertEqual(log.snapshot.rows, [blank, blank])
                continue
            }
            try await waitFor { controller.stage == .result }
            XCTAssertEqual(activations, 0)
            XCTAssertEqual(reloads, 1)
            XCTAssertEqual(log.snapshot.rows, rows)
            controller.undo()
            try await waitFor { reloads == 2 }
            XCTAssertEqual(log.snapshot.rows, [blank, blank])
            XCTAssertEqual(book.all.first?.automatic, false)
        }
    }
}
