import XCTest
@testable import PipCore

final class TableAppendTests: XCTestCase {
    final class Sheet: TableWriter, @unchecked Sendable {
        var state: TableState
        var canAppendRows: Bool { true }
        init(_ name: String, _ rows: [[String]]) {
            state = TableState(documentID: "/Demo.numbers", sheet: "Sheet", table: name,
                               headers: ["ID", "Name"], rows: rows)
        }
        func read() throws -> TableState { state }
        func replace(row: Int, expected: TableState, with values: [String]) throws {
            XCTAssertEqual(state, expected)
            if row == state.rows.count + 2 { state.rows.append(values) }
            else { state.rows[row - 2] = values }
        }
        func removeLastRow(expected: TableState) throws -> TableState {
            XCTAssertEqual(state, expected)
            state.rows.removeLast()
            return state
        }
    }

    func testFullAndPartlyEmptyTargetsRestoreExactHeight() async throws {
        for spare in 0...1 {
            let data = Sheet("Invoices", [["A1","Acme"], ["B2","Birch"], ["C3","Cedar"]])
            let log = Sheet("Log", Array(repeating: ["",""], count: spare + 1))
            let batch = TableBatch(table: log, source: data, key: "ID", today: { "today" })
            _ = await batch.observe()
            log.state.rows[0] = data.state.rows[0]
            let original = log.state
            XCTAssertTrue(TableBatch.canLearn(source: data.state, target: original, key: "ID"))
            let offered = await batch.observe()
            let review = try XCTUnwrap(offered)
            XCTAssertEqual(log.state, original)
            let result = await batch.approve(review.id)
            XCTAssertEqual(result?.phase, .done)
            XCTAssertEqual(log.state.rows, data.state.rows)
            log.state.rows[2][1] = "User edit"
            let refusal = await batch.undo(review.id)
            XCTAssertEqual(refusal, .refused)
            XCTAssertEqual(log.state.rows.count, 3)
            log.state.rows[2] = data.state.rows[2]
            let undone = await batch.undo(review.id)
            XCTAssertEqual(undone, .removed)
            XCTAssertEqual(log.state, original)
        }
    }
}
