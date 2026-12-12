import XCTest
@testable import PipCore

final class SavedRoutineTrustTests: XCTestCase {
    private final class Grid: TableWriter, @unchecked Sendable {
        var state: TableState
        init(_ table: String, _ rows: [[String]]) {
            state = TableState(documentID: "/tmp/Trust.numbers", sheet: "Ledger", table: table,
                               headers: ["ID", "Vendor"], rows: rows)
        }
        func read() throws -> TableState { state }
        func replace(row: Int, expected: TableState, with values: [String]) throws {
            guard state == expected else { throw CocoaError(.fileWriteUnknown) }
            state.rows[row - 2] = values
        }
    }

    private func teach(_ book: SavedRoutineBook, _ table: String) async throws -> (String, TableRun) {
        let data = Grid("Source", [["A1", "Blue"], ["A2", "Maple"]])
        let target = Grid(table, [["A1", "Blue"], ["", ""]])
        let batch = TableBatch(table: target, source: data, key: "ID", savedRoutines: book, today: { "today" })
        let offered = await batch.prepare()
        let run = try XCTUnwrap(offered)
        let done = await batch.approve(run.id)
        XCTAssertTrue(book.save(try XCTUnwrap(done?.candidate), name: table))
        return (try XCTUnwrap(book.all.first).id, run)
    }

    func testDurableThresholdResetAndReplay() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let book = SavedRoutineBook(url: file)
        let (id, _) = try await teach(book, "Log")
        XCTAssertEqual(book.all.first?.verifiedRuns, 0)
        XCTAssertEqual(book.all.first?.allowsAutomatic, true)
        XCTAssertFalse(book.recordVerified("missing", runID: "test"))
        XCTAssertFalse(book.recordVerified(id, runID: " "))
        for n in 1...3 {
            XCTAssertTrue(book.recordVerified(id, runID: "\(n)"))
            XCTAssertTrue(book.recordVerified(id, runID: "\(n)"))
            XCTAssertEqual(book.all.first?.verifiedRuns, n)
            XCTAssertEqual(book.all.first?.automatic, n == 3)
        }
        let restarted = SavedRoutineBook(url: file)
        XCTAssertEqual(restarted.all.first?.automatic, true)
        XCTAssertTrue(restarted.resetTrust(id))
        let reset = SavedRoutineBook(url: file)
        XCTAssertTrue(reset.recordVerified(id, runID: "2"))
        XCTAssertEqual(reset.all.first?.verifiedRuns, 0)
        XCTAssertFalse(try XCTUnwrap(reset.all.first).automatic)
        XCTAssertTrue(reset.setAutomatic(id, allowed: false))
        for n in 4...6 { reset.recordVerified(id, runID: "\(n)") }
        XCTAssertEqual(reset.all.first?.automatic, false)
        XCTAssertEqual(SavedRoutineBook(url: file).all.first?.allowsAutomatic, false)
        XCTAssertTrue(reset.setAutomatic(id, allowed: true))
        XCTAssertEqual(reset.all.first?.verifiedRuns, 0)
        XCTAssertTrue(reset.remove(id))
        XCTAssertFalse(reset.recordVerified(id, runID: "7"))
        let (newID, _) = try await teach(reset, "Log")
        XCTAssertNotEqual(id, newID)
        XCTAssertEqual(reset.all.first?.verifiedRuns, 0)
    }

    func testScopedGlobalAndConcurrentEvidence() async throws {
        let book = SavedRoutineBook(url: nil)
        let (first, review) = try await teach(book, "First")
        let (second, _) = try await teach(book, "Second")
        DispatchQueue.concurrentPerform(iterations: 60) { index in
            book.recordVerified(first, runID: "\(index % 3)")
            book.recordVerified(second, runID: "\(index % 3)")
        }
        XCTAssertEqual(book.all.map(\.verifiedRuns), [3, 3])
        XCTAssertTrue(book.confirm("Always skip Blue", scope: .routine, for: review))
        XCTAssertEqual(book.all.map(\.verifiedRuns), [3, 0])
        book.recordVerified(first, runID: "next")
        XCTAssertTrue(book.removeRule("Always skip Blue", routineID: first))
        XCTAssertEqual(book.all.map(\.verifiedRuns), [3, 0])
        XCTAssertTrue(book.confirm("Always skip Maple", scope: .everywhere, for: review))
        XCTAssertEqual(book.all.map(\.verifiedRuns), [0, 0])
        book.recordVerified(second, runID: "next")
        XCTAssertTrue(book.removeRule("Always skip Maple", routineID: nil))
        XCTAssertEqual(book.all.map(\.verifiedRuns), [0, 0])
    }
}
