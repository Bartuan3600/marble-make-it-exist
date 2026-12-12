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
        try await waitFor { controller.stage == .result }
        XCTAssertEqual(log.snapshot.rows, [invoices[0], invoices[2], empty[2], empty[3]])
        XCTAssertTrue(look?.skippedSummary?.contains("Acme") == true)
        XCTAssertNotNil(look?.saveRoutineName)
        XCTAssertTrue(controller.input?.status.listening == true)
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
        controller.offer(review, from: batch)
        let staleYes = try XCTUnwrap(voice.reply)
        controller.leftVoiceWindow()
        XCTAssertNil(voice.reply)
        staleYes("Yes")
        XCTAssertEqual(controller.stage, .review)
        controller.returnedToVoiceWindow()
        XCTAssertTrue(controller.input?.status.listening == true)
        try voice.say("Yes")
        try await waitFor { controller.stage == .result }
        let staleSave = try XCTUnwrap(voice.reply)
        controller.leftVoiceWindow()
        XCTAssertNil(voice.reply)
        staleSave("Save as repeat invoices")
        XCTAssertTrue(book.all.isEmpty)
        controller.undo()
        try await waitFor { controller.kept?.undone == true }
        XCTAssertEqual(log.snapshot.rows[1], ["", "", ""])
    }
}
