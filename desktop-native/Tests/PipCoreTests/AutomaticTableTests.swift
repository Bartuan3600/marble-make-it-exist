import XCTest
@testable import PipCore

final class AutomaticTableTests: XCTestCase {
    private final class Memory: TableWriter, @unchecked Sendable {
        let allowsVoiceApproval = true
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

    func testThreeCleanRunsThenAutomaticAndLateUndo() async throws {
        let book = SavedRoutineBook(url: nil)
        let log = table("Log", [invoices[0], blank, blank, blank])
        let first = batch(book, log)
        let example = await first.prepare()
        let done = await first.approve(try XCTUnwrap(example).id)
        XCTAssertTrue(book.save(try XCTUnwrap(done?.candidate), name: "Invoices"))
        var earlier: (TableBatch, TableRun.ID)?
        for n in 1...4 {
            let target = table("Log", Array(repeating: blank, count: 4))
            let run = batch(book, target)
            let offered = await run.observe()
            let review = try XCTUnwrap(offered)
            XCTAssertEqual(review.automaticEligible, n == 4)
            let auto = await run.approveAutomatically(review.id)
            if n < 4 {
                XCTAssertNil(auto)
                XCTAssertEqual(target.state.rows[0], blank)
                let result = await run.approve(review.id)
                XCTAssertEqual(result?.phase, .done)
                if n == 1 { earlier = (run, review.id) }
            } else {
                XCTAssertEqual(auto?.phase, .done)
            }
            XCTAssertEqual(book.all.first?.verifiedRuns, n)
            XCTAssertEqual(target.state.rows, invoices)
        }
        let next = batch(book, table("Log", Array(repeating: blank, count: 4)))
        let pending = await next.observe()
        let old = try XCTUnwrap(earlier)
        let undone = await old.0.undo(old.1)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(book.all.first?.verifiedRuns, 0)
        let stale = await next.approveAutomatically(try XCTUnwrap(pending).id)
        XCTAssertNil(stale)
    }

    func testRevocationAtProgressAndFailureInvalidateTrust() async throws {
        let book = SavedRoutineBook(url: nil)
        let log = table("Log", [invoices[0], blank, blank, blank])
        let first = batch(book, log)
        let example = await first.prepare()
        let done = await first.approve(try XCTUnwrap(example).id)
        XCTAssertTrue(book.save(try XCTUnwrap(done?.candidate), name: "Invoices"))
        let id = try XCTUnwrap(book.all.first).id
        for fail in [true, false] {
            for _ in 0..<3 { XCTAssertTrue(book.recordVerified(id, runID: UUID().uuidString)) }
            let target = table("Log", Array(repeating: blank, count: 4))
            if fail { target.failAt = 3 }
            let run = batch(book, target)
            let offered = await run.observe()
            let review = try XCTUnwrap(offered)
            XCTAssertTrue(review.automaticEligible)
            let result = await run.approveAutomatically(review.id) { _ in
                if !fail { book.setAutomatic(id, allowed: false) }
            }
            XCTAssertEqual(result?.phase, fail ? .failed(2) : .stopped)
            XCTAssertEqual(target.state.rows[0], fail ? invoices[0] : blank)
            XCTAssertEqual(target.state.rows[1], blank)
            XCTAssertEqual(book.all.first?.verifiedRuns, 0)
        }
    }
}
