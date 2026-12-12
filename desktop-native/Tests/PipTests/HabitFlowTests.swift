import AppKit
import CoreText
import XCTest
import PipCore
@testable import Pip

/// The app's own parts together: the watcher that looks every second, the recognition, the pill and the engine
/// that writes. Real PDF files, a table in memory, made-up names. No Numbers, no Accessibility, no saved data.
@MainActor
final class HabitFlowTests: XCTestCase {
    private let headers = ["Note", "From", "Delivered"]
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("habit-flow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func waitFor(_ what: String, seconds: Double = 8, _ check: () -> Bool) async throws {
        for _ in 0..<Int(seconds * 50) {
            if check() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("waited for: \(what)")
        throw CocoaError(.coderInvalidValue)
    }

    private func start(_ sheet: MemoryTable, _ habits: HabitBook) -> (TableWatcher, TableRoutine, ActivityTrail) {
        let trail = ActivityTrail(), routine = TableRoutine()
        routine.bringFront = { true }
        let place = TablePlace(path: "/Demo/Warehouse.numbers", sheet: "2026", tables: ["Goods in"]), headers = headers
        let source = TableSource(isActive: { true }, locate: { place }, pairs: { _ in [] },
                                 open: { _ in [OpenTable(table: sheet, name: "Goods in", headers: headers, bundleID: "numbers")] })
        let watcher = TableWatcher(source: source, trail: trail, routine: routine, limit: { nil }, names: { [] }, isOff: { _ in false },
                                   habits: habits)
        routine.onAnswer = { habits.answer($1, to: $0.id) }
        watcher.start()
        return (watcher, routine, trail)
    }

    func testTwoRowsByHandThenEtiDoesTheRestAndNextTimeAtOnce() async throws {
        let senders = ["Birch Logistics", "Elm Freight", "Fern Cargo", "Ochre Haulage"]
        let files = try senders.enumerated().map { try pdf("note-\($0.offset)", number: 201 + $0.offset, from: $0.element) }
        let empty = Array(repeating: ["", "", ""], count: 8)
        func state(_ rows: [[String]]) -> TableState {
            TableState(documentID: "/Demo/Warehouse.numbers", sheet: "2026", table: "Goods in", headers: headers, rows: rows)
        }
        let sheet = MemoryTable(state(empty)), habits = HabitBook(url: nil)
        let (watcher, routine, trail) = start(sheet, habits)
        defer { watcher.stop() }
        var said: [String] = []
        routine.onChange = { look, _ in if let text = look?.text, said.last != text { said.append(text) } }
        func open(_ n: Int) throws {
            trail.pretend(files[n], text: try XCTUnwrap(OpenedPDF.text(of: XCTUnwrap(OpenedPDF.Version(of: files[n])))))
        }

        try open(0)
        try await Task.sleep(for: .seconds(2.5))                      // the watcher has seen the empty table
        XCTAssertEqual(routine.stage, .off, "nothing to offer before the person did anything")
        sheet.type(row: 0, ["DN-201", "Birch Logistics", ""])
        try await Task.sleep(for: .seconds(1.2))
        sheet.type(row: 0, ["DN-201", "Birch Logistics", "2026-11-03"])
        try await waitFor("the first row is understood") { said.contains("I saw how. Do one more and I’ll offer the rest.") }

        try open(1)
        sheet.type(row: 1, ["DN-202", "Elm Freight", "2026-11-03"])
        try await waitFor("the offer") { routine.stage == .review }
        XCTAssertEqual(routine.plan?.title, "Log delivery notes")
        XCTAssertEqual(routine.plan?.reasons.first, "You did 2 of these yourself")
        XCTAssertEqual(sheet.snapshot.rows[2], empty[2], "nothing is written before the yes")

        routine.accept()
        try await waitFor("the run") { routine.stage == .result }
        XCTAssertEqual(sheet.snapshot.rows.map { $0[0] }, ["DN-201", "DN-202", "DN-203", "DN-204", "", "", "", ""])
        XCTAssertEqual(sheet.snapshot.rows[3], ["DN-204", "Ochre Haulage", "2026-11-03"])
        XCTAssertEqual(habits.all.first?.isUsual, true, "the yes")
        XCTAssertEqual(habits.all.first?.byHand, 2, "Eti's own rows teach nothing")
        routine.waveOff()
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertEqual(habits.all.first?.byHand, 2)
        XCTAssertEqual(routine.stage, .off, "everything is there, so there is nothing to offer")
        watcher.stop()

        // Another day, an empty table of the same shape: the offer comes when one note is opened.
        let next = MemoryTable(state(empty))
        let (later, again, seen) = start(next, habits)
        defer { later.stop() }
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(again.stage, .off)
        seen.pretend(files[2], text: try XCTUnwrap(OpenedPDF.text(of: XCTUnwrap(OpenedPDF.Version(of: files[2])))))
        try await waitFor("the offer without a typed row") { again.stage == .review }
        XCTAssertEqual(again.latest?.run.preview.rows.count, 4)
        again.waveOff()
        try await waitFor("the no") { again.stage == .off }
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertEqual(again.stage, .off, "a no is not asked again")
        XCTAssertEqual(next.snapshot.rows, empty)
    }

    func testUndoMakesItAskForAnotherExample() async throws {
        let files = try (0..<3).map { try pdf("note-\($0)", number: 1 + $0, from: "Elm Freight") }
        let sheet = MemoryTable(TableState(documentID: "/Demo/Warehouse.numbers", sheet: "2026", table: "Goods in", headers: headers,
                                           rows: Array(repeating: ["", "", ""], count: 6)))
        let habits = HabitBook(url: nil)
        let (watcher, routine, trail) = start(sheet, habits)
        defer { watcher.stop() }
        for n in 0..<2 {
            trail.pretend(files[n], text: try XCTUnwrap(OpenedPDF.text(of: XCTUnwrap(OpenedPDF.Version(of: files[n])))))
            try await Task.sleep(for: .seconds(2.5))
            sheet.type(row: n, ["DN-\(n + 1)", "Elm Freight", "2026-11-03"])
        }
        try await waitFor("the offer") { routine.stage == .review }
        routine.accept()
        try await waitFor("the run") { routine.stage == .result }
        routine.undo()
        try await waitFor("the undo") { routine.kept?.undone == true }
        XCTAssertEqual(sheet.snapshot.rows[2], ["", "", ""])
        XCTAssertEqual(habits.all.first?.isUsual, false)
        try await Task.sleep(for: .seconds(5))
        XCTAssertEqual(routine.stage, .off, "what was taken back is not offered again")
    }

    private func pdf(_ name: String, number: Int, from sender: String) throws -> URL {
        let url = dir.appendingPathComponent(name + ".pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let lines = ["Delivery note", "Delivery note no.: DN-\(number)", "Sender: \(sender)", "Delivery date: 3 November 2026"]
        for (i, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: 72, y: 720 - CGFloat(i) * 28)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
                string: line, attributes: [.font: NSFont(name: "Helvetica", size: 14)!])), context)
        }
        context.endPDFPage()
        context.closePDF()
        return url
    }
}
