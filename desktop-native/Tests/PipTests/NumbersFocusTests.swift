import XCTest
import PipCore
@testable import Pip

/// A simulated Numbers adapter. The engine/controller are real. No system window is opened.
@MainActor
final class NumbersFocusTests: XCTestCase {
    private final class Workbook: TableWriter, @unchecked Sendable {
        enum Front { case intended, otherApp, otherDocument, otherSheet }
        let invoices = [["A01", "Birch"], ["A02", "Acme"], ["A03", "Orchid"]]
        private let lock = NSLock()
        private var front = Front.intended
        private var writes: [Int] = []
        private var loseReadback = false
        private var log = TableState(documentID: "/Demo/Focus.numbers", sheet: "Billing", table: "Log",
                                     headers: ["ID", "Vendor"], rows: [["A01", "Birch"], ["", ""], ["", ""]])

        func select(_ window: Front) { lock.withLock { front = window } }
        var active: Bool { lock.withLock { front == .intended } }
        func switchAfterWriting() { lock.withLock { loseReadback = true } }
        var written: [Int] { lock.withLock { writes } }
        func read() throws -> TableState {
            try lock.withLock {
                guard front == .intended else { throw TableFocusLoss.beforeWrite }
                return log
            }
        }
        func replace(row: Int, expected: TableState, with values: [String]) throws {
            try lock.withLock {
                guard front == .intended else { throw TableFocusLoss.beforeWrite }
                guard expected == log else { throw CocoaError(.fileWriteUnknown) }
                log.rows[row - 2] = values
                writes.append(row)
                if loseReadback {
                    loseReadback = false
                    front = .otherApp
                }
            }
        }
    }

    private func prepare(_ workbook: Workbook) async throws -> TableRoutine {
        let source = MemoryTable(TableState(documentID: "/Demo/Focus.numbers", sheet: "Billing", table: "Source",
                                            headers: ["ID", "Vendor"], rows: workbook.invoices))
        let batch = TableBatch(table: workbook, source: source, key: "ID")
        let review = await batch.prepare()
        let controller = TableRoutine()
        controller.canListen = { workbook.active }
        controller.bringFront = { workbook.active }
        controller.offer(try XCTUnwrap(review), from: batch)
        return controller
    }

    private enum WaitError: Error { case timeout }
    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<500 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw WaitError.timeout
    }

    func testSwitchImmediatelyAfterApprovalWaitsForOriginalDocumentAndSheet() async throws {
        let workbook = Workbook()
        let controller = try await prepare(workbook)
        var face: PillLook?
        controller.onChange = { next, _ in face = next }
        controller.accept()
        workbook.select(.otherApp)
        try await waitFor { face?.text == "Waiting for Numbers…" }
        XCTAssertEqual(controller.stage, .working)
        XCTAssertEqual(face?.accessory, .progress(step: 0, of: 2, stop: true))
        for window in [Workbook.Front.otherDocument, .otherSheet] {
            workbook.select(window)
            try await Task.sleep(for: .milliseconds(450))
            XCTAssertEqual(workbook.written, [])
            XCTAssertTrue(controller.isBusy)
        }
        workbook.select(.intended)
        try await waitFor { controller.stage == .result }
        XCTAssertEqual(workbook.written, [3, 4])
        XCTAssertEqual(try workbook.read().rows, workbook.invoices)
        XCTAssertEqual(face?.accessory, .undo)
    }

    func testStopWhileWaitingKeepsVerifiedPrefixUndoable() async throws {
        let workbook = Workbook()
        let controller = try await prepare(workbook)
        controller.onChange = { face, _ in
            if face?.routine?.verifiedCount == 1 { workbook.select(.otherApp) }
        }
        controller.accept()
        try await waitFor { controller.kept?.run.waitingForNumbers == true }
        controller.onChange = { _, _ in }
        controller.waveOff()
        try await waitFor { controller.stage == .result }
        XCTAssertEqual(controller.kept?.run.phase, .stopped)
        XCTAssertEqual(workbook.written, [3])
        workbook.select(.intended)
        controller.undo()
        try await waitFor { controller.kept?.undone == true }
        XCTAssertEqual(workbook.written, [3, 3])
        XCTAssertEqual(try workbook.read().rows, [workbook.invoices[0], ["", ""], ["", ""]])
    }

    func testSwitchAfterAssignmentRetriesOnlyReadback() async throws {
        let workbook = Workbook()
        let controller = try await prepare(workbook)
        workbook.switchAfterWriting()
        controller.accept()
        try await waitFor { controller.kept?.run.waitingForNumbers == true }
        XCTAssertEqual(workbook.written, [3])
        XCTAssertEqual(controller.kept?.run.preview.verifiedCount, 0)
        workbook.select(.intended)
        try await waitFor { controller.stage == .result }
        XCTAssertEqual(workbook.written, [3, 4])
        XCTAssertEqual(controller.kept?.run.preview.verifiedCount, 2)
    }
}
