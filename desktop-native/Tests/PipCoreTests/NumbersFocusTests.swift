import XCTest
@testable import PipCore

/// Exercise the adapter's JSON boundary and the real approval loop without activating Numbers.
final class NumbersFocusTests: XCTestCase {
    private final class Work: @unchecked Sendable {
        enum Loss { case before, after, unknown }
        let file = URL(fileURLWithPath: "/tmp/Focus.numbers")
        let loss: Loss
        var source: TableState
        var target: TableState
        var writes: [Int] = []
        var paused = 0
        var triggered = false
        var readsAway = 0

        init(_ loss: Loss) {
            self.loss = loss
            source = TableState(documentID: file.path, sheet: "Ledger", table: "Source",
                                headers: ["Invoice", "Vendor"],
                                rows: [["A1", "Blue"], ["A2", "Maple"], ["A3", "Sky"]])
            target = TableState(documentID: file.path, sheet: "Ledger", table: "Log",
                                headers: source.headers, rows: [source.rows[0], ["", ""], ["", ""]])
        }

        func batch() throws -> TableBatch {
            let from = try NumbersDocument(file: file, sheet: "Ledger", table: "Source") { [self] _ in
                if readsAway > 0 {
                    readsAway -= 1
                    return try JSONEncoder().encode("notFront")
                }
                return try JSONEncoder().encode(source)
            }
            let to = try NumbersDocument(file: file, sheet: "Ledger", table: "Log") { [self] data in
                struct Request: Decodable {
                    var row: Int?
                    var values: [String]?
                    var source, expected: TableState?
                }
                let request = try JSONDecoder().decode(Request.self, from: data)
                if let row = request.row, let values = request.values {
                    guard request.expected == target, request.source == nil || request.source == source
                    else { throw NumbersDocument.Failure.changed }
                    let interrupt = row == 4 && !triggered
                    if interrupt {
                        triggered = true
                        if loss == .before { return try JSONEncoder().encode("notFront") }
                    }
                    writes.append(row)
                    target.rows[row - 2] = values
                    if interrupt {
                        if loss == .unknown { throw NumbersDocument.Failure.unavailable }
                        return try JSONEncoder().encode("awaitReadback")
                    }
                }
                return try JSONEncoder().encode(target)
            }
            return TableBatch(table: to, source: from, key: "Invoice", today: { "today" })
        }
    }

    func testPreAndPostWriteFocusLossResumeExactlyOnce() async throws {
        for loss in [Work.Loss.before, .after] {
            let work = Work(loss)
            let batch = try work.batch()
            let prepared = await batch.prepare()
            let id = try XCTUnwrap(prepared).id
            let result = await batch.approve(id) { update in
                guard update.waitingForNumbers else { return }
                work.paused += 1
                work.readsAway = 1
                XCTAssertEqual(update.phase, .working(2))
                XCTAssertEqual(update.preview.rows[1].state, loss == .before ? .pending : .written)
                XCTAssertEqual(work.writes, loss == .before ? [3] : [3, 4])
                let premature = await batch.undo(id)
                XCTAssertEqual(premature, .refused)
            }
            XCTAssertEqual(work.paused, 1)
            XCTAssertEqual(result?.phase, .done)
            XCTAssertEqual(result?.waitingForNumbers, false)
            XCTAssertEqual(work.writes, [3, 4])
            let undone = await batch.undo(id)
            XCTAssertEqual(undone, .removed)
            XCTAssertEqual(work.writes, [3, 4, 4, 3])
        }
    }

    func testStopWhileAwayUndoesOnlyVerifiedRows() async throws {
        for loss in [Work.Loss.before, .after] {
            let work = Work(loss)
            let batch = try work.batch()
            let prepared = await batch.prepare()
            let id = try XCTUnwrap(prepared).id
            let result = await batch.approve(id) { update in
                if update.waitingForNumbers { await batch.stop(id) }
            }
            XCTAssertEqual(result?.phase, .stopped)
            XCTAssertEqual(result?.waitingForNumbers, false)
            XCTAssertEqual(result?.preview.verifiedCount, 1)
            let undo = await batch.undo(id)
            XCTAssertEqual(undo, .removed)
            XCTAssertEqual(work.writes, loss == .before ? [3, 3] : [3, 4, 3])
            XCTAssertEqual(work.target.rows[2], loss == .before ? ["", ""] : work.source.rows[2])
        }
    }

    func testChangedInputsOrReadbackFailWithoutRetry() async throws {
        for loss in [Work.Loss.before, .after, .unknown] {
            let work = Work(loss)
            let batch = try work.batch()
            let prepared = await batch.prepare()
            let id = try XCTUnwrap(prepared).id
            let result = await batch.approve(id) { update in
                guard update.waitingForNumbers else { return }
                if loss == .before { work.source.rows[2][1] = "Changed" }
                else { work.target.rows[2][1] = "Edited" }
            }
            XCTAssertEqual(result?.phase, .failed(2))
            XCTAssertEqual(result?.preview.verifiedCount, 1)
            XCTAssertEqual(result?.waitingForNumbers, false)
            XCTAssertEqual(work.writes, loss == .before ? [3] : [3, 4])
            XCTAssertNil(result?.candidate)
        }
    }
}
