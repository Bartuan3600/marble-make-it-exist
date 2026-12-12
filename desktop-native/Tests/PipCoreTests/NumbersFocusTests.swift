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

    private final class AdapterFixture: @unchecked Sendable {
        let file = URL(fileURLWithPath: "/tmp/Focus.numbers")
        let source: TableState
        var target: TableState
        var front = true
        var resumes: [Int] = []
        var writes: [Int] = []
        let split: Int

        init(_ split: Int) {
            self.split = split
            source = TableState(documentID: file.path, sheet: "Ledger", table: "Source",
                                headers: ["Invoice", "Vendor"], rows: [["A1", "Blue"], ["A2", "Maple"]])
            target = TableState(documentID: file.path, sheet: "Ledger", table: "Log",
                                headers: source.headers, rows: [source.rows[0]])
        }

        func batch() throws -> TableBatch {
            let from = try NumbersDocument(file: file, sheet: "Ledger", table: "Source") { [self] _ in
                try JSONEncoder().encode(source)
            }
            let to = try NumbersDocument(file: file, sheet: "Ledger", table: "Log",
                                         frontmost: { [self] in front }) { [self] data in
                struct Request: Decodable {
                    var append, remove: Bool?
                    var resume: Int?
                    var expected, source: TableState?
                    var values: [String]?
                }
                let request = try JSONDecoder().decode(Request.self, from: data)
                if let expected = request.expected {
                    guard expected == target else { throw NumbersDocument.Failure.changed }
                    if request.remove == true {
                        target.rows.removeLast()
                    } else {
                        guard request.source == source, let values = request.values else {
                            throw NumbersDocument.Failure.invalid
                        }
                        if request.append == true {
                            target.rows.append(["", ""])
                            for i in 0..<split {
                                writes.append(i)
                                target.rows[1][i] = values[i]
                            }
                            if split == 2 {
                                front = false
                                throw NumbersDocument.Failure.unavailable
                            }
                            return try JSONEncoder().encode("partial:\(split)")
                        }
                        let resume = try XCTUnwrap(request.resume)
                        resumes.append(resume)
                        for i in resume..<2 {
                            writes.append(i)
                            target.rows[1][i] = values[i]
                        }
                    }
                }
                return try JSONEncoder().encode(target)
            }
            return TableBatch(table: to, source: from, key: "Invoice", today: { "today" })
        }
    }

    func testAppendedPrefixAndLostAppleEventReplyNeverReplayCells() async throws {
        for split in 0...2 {
            let fixture = AdapterFixture(split)
            let batch = try fixture.batch()
            let initial = fixture.target
            let prepared = await batch.prepare()
            let id = try XCTUnwrap(prepared).id
            let result = await batch.approve(id) { update in
                if update.waitingForNumbers { fixture.front = true }
            }
            XCTAssertEqual(result?.phase, .done)
            XCTAssertEqual(fixture.writes, [0, 1])
            XCTAssertEqual(fixture.resumes, split == 2 ? [] : [split])
            XCTAssertEqual(fixture.target.rows, fixture.source.rows)
            let undo = await batch.undo(id)
            XCTAssertEqual(undo, .removed)
            XCTAssertEqual(fixture.target, initial)
        }
    }

    func testManualChangeWhilePausedDisallowsPartialContinuation() async throws {
        let fixture = AdapterFixture(1)
        let batch = try fixture.batch()
        let prepared = await batch.prepare()
        let id = try XCTUnwrap(prepared).id
        let result = await batch.approve(id) { update in
            if update.waitingForNumbers { fixture.target.rows[1][0] = "Edited" }
        }
        XCTAssertEqual(result?.phase, .failed(1))
        XCTAssertEqual(fixture.writes, [0])
        XCTAssertTrue(fixture.resumes.isEmpty)
        XCTAssertEqual(fixture.target.rows[1], ["Edited", ""])
        let undo = await batch.undo(id)
        XCTAssertEqual(undo, .refused)
    }

    func testReadDiagnosticsNeverIncludeWorkbookOrCellData() async throws {
        for code in ["locked", "header", "dimensions", "formula", "format", "value", "numeric", "bridge", "changed"] {
            let sheet = try NumbersDocument(file: URL(fileURLWithPath: "/tmp/Private.numbers"),
                                            sheet: "Ledger", table: "Private") { _ in
                try JSONEncoder().encode(code)
            }
            XCTAssertThrowsError(try sheet.read()) { error in
                XCTAssertEqual(NumbersDocument.diagnostic(error), code)
            }
        }
        let privateError = NSError(domain: "Private", code: 123, userInfo: [NSLocalizedDescriptionKey: "Private data"])
        XCTAssertEqual(NumbersDocument.diagnostic(privateError), "bridge")
        XCTAssertEqual(NumbersDocument.diagnostic(TableFocusLoss.beforeWrite), "focus")
    }
}
