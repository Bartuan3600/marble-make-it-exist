import AppKit
import CoreText
import XCTest
@testable import PipCore

/// Documents of one known process (#119): four statements that are worded and laid out differently, read into one table.
/// Everything here is made up. The sample PDFs come from fixtures/statements/make.swift.
final class ProcessDocumentsTests: XCTestCase {
    private var dir: URL!
    private let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("fixtures/statements")

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pip-process-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private let statements = KnownProcess(
        id: "commission-statements", name: "Log commission statements", item: "statement", items: "statements",
        documentPhrases: ["Commission statement", "Provisionsabrechnung"], tableWords: ["commission"],
        fields: [.init("Statement", aliases: ["Statement no.", "Reference", "Abrechnungsnr.", "Abrechnungsnummer"], isKey: true),
                 .init("Insurer", aliases: ["Versicherer", "Carrier", "Gesellschaft"]),
                 .init("Period", aliases: ["Zeitraum", "Month"]),
                 .init("Commission", aliases: ["Provision", "Commission due", "Provisionsbetrag", "Auszahlungsbetrag"])],
        steps: [], canFinish: true)
    private let invoices = KnownProcess(
        id: "supplier-invoices", name: "Log supplier invoices", item: "invoice", items: "invoices",
        documentPhrases: ["Invoice", "Rechnung"], tableWords: ["invoice"],
        fields: [.init("Invoice", aliases: ["Invoice no.", "Rechnungsnr."], isKey: true),
                 .init("Supplier", aliases: ["Lieferant"]), .init("Date", aliases: ["Datum"]),
                 .init("Amount", aliases: ["Betrag"])],
        steps: [], canFinish: true)

    private let good = ["Commission statement", "Statement no.: COM-1", "Insurer: Nordlicht", "Period: November 2026", "Commission: €5.00"]

    @discardableResult
    private func pdf(_ name: String, _ lines: [String]) throws -> URL {
        let url = dir.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        for (i, line) in lines.enumerated() {
            ctx.textPosition = CGPoint(x: 72, y: 720 - CGFloat(i) * 28)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
                string: line, attributes: [.font: NSFont(name: "Helvetica", size: 14)!])), ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    private func values(_ lines: [String], _ process: KnownProcess? = nil) -> [String]? {
        try? result(lines, process ?? statements).get()
    }

    private func reason(_ lines: [String]) -> String? {
        if case .failure(let problem) = result(lines, statements) { return problem.reason }
        return nil
    }

    private func result(_ lines: [String], _ process: KnownProcess) -> Result<[String], ProcessDocuments.Problem> {
        ProcessDocuments.values(in: lines.joined(separator: "\n"), process)
    }

    // MARK: The sample files

    func testFourWordingsBecomeOneTable() throws {
        let files = try FileManager.default.contentsOfDirectory(at: samples, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "pdf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertEqual(files.count, 5)
        let source = try ProcessDocuments(process: statements, files: files)
        let state = try source.read()
        XCTAssertEqual(state.headers, ["Statement", "Insurer", "Period", "Commission"])
        XCTAssertEqual(state.rows, [["COM-1101", "Nordlicht", "Nov 2026", "€1,240.00"], ["COM-1102", "Alpenrose", "Nov 2026", "€860.50"],
                                    ["COM-1103", "Hafenblick", "Nov 2026", "€2,315.00"], ["COM-1104", "Meridian", "Nov 2026", "€640.00"]])
        XCTAssertEqual(state.sheet, "PDF")
        XCTAssertEqual(state.table, "statements")
        XCTAssertEqual(state.documentID, samples.standardizedFileURL.path)
        XCTAssertEqual(source.reading().skipped.map(\.file.lastPathComponent), ["Office party notes.pdf"])
        XCTAssertEqual(source.reading().skipped.map(\.reason), ["another kind of document"])
        XCTAssertEqual(try source.read(), state)
    }

    func testInvoicesAreTheirOwnKind() throws {
        let files = ["INV-301", "INV-302"].map { samples.appendingPathComponent("invoices/\($0).pdf") }
        XCTAssertEqual(try ProcessDocuments(process: invoices, files: files).read().rows,
                       [["INV-301", "Papierhaus Quendel", "2026-11-03", "€142.80"], ["INV-302", "Studio Farnkraut", "2026-11-17", "€416.50"]])
        let wrong = try ProcessDocuments(process: statements, files: files)
        XCTAssertEqual(wrong.reading().skipped.map(\.reason), ["another kind of document", "another kind of document"])
        XCTAssertThrowsError(try wrong.read())
    }

    func testStatementsFillALogAndUndo() async throws {
        let names = ["Nordlicht", "Alpenrose", "Hafenblick", "Meridian"]
        let source = try ProcessDocuments(process: statements, files: names.map { samples.appendingPathComponent("\($0).pdf") })
        let log = dir.appendingPathComponent("log.csv")
        try Data("Statement,Insurer,Period,Commission\nCOM-1101,Nordlicht,Nov 2026,\"€1,240.00\"\n".utf8).write(to: log)
        let table = try DocumentFiles.tables(at: log)[0]
        let batch = TableBatch(table: table, source: source, key: "Statement", today: { "2026-12-12" })
        let pending = await batch.prepare()
        let run = try XCTUnwrap(pending)
        XCTAssertEqual(run.preview.rows.count, 3)
        let done = await batch.approve(run.id)
        XCTAssertEqual(done?.phase, .done)
        XCTAssertEqual(try table.read().rows.prefix(4).map { $0 }, try source.read().rows)
        let undone = await batch.undo(run.id)
        XCTAssertEqual(undone, .removed)
    }

    // MARK: Files that do not fit

    /// They all have a number, a supplier, a date and an amount, and name an invoice.
    func testLookAlikesNextToAnInvoiceAddNoRow() throws {
        let body = ["Supplier: Birch Office", "Date: 3 December 2026", "Amount: €20.00"]
        let files = try [
            pdf("invoice.pdf", ["Birch Office", "Invoice", "Invoice no.: B-1"] + body),
            pdf("proforma.pdf", ["Birch Office", "Proforma Invoice", "Invoice no.: B-2"] + body),
            pdf("credit.pdf", ["Birch Office", "Credit Note", "Invoice no.: B-3"] + body + ["For a returned item on your invoice."]),
            pdf("reminder.pdf", ["Birch Office", "Payment Reminder", "Invoice no.: B-4"] + body + ["This invoice is overdue."]),
            pdf("second.pdf", ["Birch Office", "2nd Reminder", "Invoice no.: B-5"] + body + ["This invoice is overdue."]),
            pdf("cancelled.pdf", ["Birch Office", "Invoice no.: B-6"] + body + ["This document cancels our invoice B-1."]),
            pdf("storno.pdf", ["Birch Office", "Stornorechnung", "Rechnungsnr.: B-7"] + body + ["Zur Rechnung B-1"]),
        ]
        let process = try XCTUnwrap(ProcessLibrary.all.first { $0.id == "supplier-invoices" })
        let reading = try ProcessDocuments(process: process, files: files).reading()
        XCTAssertEqual(reading.rows.map(\.values), [["B-1", "Birch Office", "2026-12-03", "€20.00"]])
        XCTAssertEqual(Set(reading.skipped.map(\.reason)), [ProcessDocuments.otherKind])
        XCTAssertEqual(reading.skipped.count, 6)
    }

    /// Eti knows what it is, but a row needs a number. None is made up, and the file is named.
    func testAStatementWithoutANumberAddsNoRow() throws {
        let file = try pdf("a.pdf", ["Commission statement", "Insurer: Nordlicht", "Broker: Elm Partners", "Policy number: P-77",
                                     "Period: November 2026", "Commission: €5.00"])
        let process = try XCTUnwrap(ProcessLibrary.all.first { $0.id == "commission-statements" })
        let source = try ProcessDocuments(process: process, files: [file])
        XCTAssertEqual(source.reading().skipped.map(\.reason), ["no Statement"])
        XCTAssertThrowsError(try source.read())
    }

    func testTheSameNumberTwiceLeavesBothOut() throws {
        let a = try pdf("a.pdf", good), b = try pdf("b.pdf", good.map { $0.replacingOccurrences(of: "COM-1", with: "com-1") })
        let c = try pdf("c.pdf", good.map { $0.replacingOccurrences(of: "COM-1", with: "COM-2") })
        let source = try ProcessDocuments(process: statements, files: [a, b, c])
        XCTAssertEqual(try source.read().rows.map { $0[0] }, ["COM-2"])
        XCTAssertEqual(source.reading().skipped, [.init(file: a.standardizedFileURL, reason: "COM-1 is in more than one file"),
                                                  .init(file: b.standardizedFileURL, reason: "com-1 is in more than one file")])
    }

    func testAFileThatCannotBeReadDoesNotStopTheOthers() throws {
        let broken = dir.appendingPathComponent("broken.pdf"), note = dir.appendingPathComponent("note.txt")
        try Data("not a PDF".utf8).write(to: broken)
        try Data("Commission statement".utf8).write(to: note)
        let source = try ProcessDocuments(process: statements, files: [broken, dir.appendingPathComponent("gone.pdf"), note,
                                                                       pdf("empty.pdf", []), pdf("good.pdf", good)])
        XCTAssertEqual(try source.read().rows, [["COM-1", "Nordlicht", "Nov 2026", "€5.00"]])
        XCTAssertEqual(source.reading().skipped.map(\.reason), ["cannot be read", "cannot be read", "not a PDF", "has no text"])
    }

    func testAChangedFileIsReadAgain() throws {
        let source = try ProcessDocuments(process: statements, files: [pdf("a.pdf", good)])
        let before = try source.read()
        XCTAssertEqual(try source.read(), before)
        try pdf("a.pdf", good.map { $0.replacingOccurrences(of: "€5.00", with: "€6.00") })
        XCTAssertNotEqual(try source.read(), before)
        XCTAssertEqual(try source.read().rows[0][3], "€6.00")
    }

    func testBadInput() {
        XCTAssertThrowsError(try ProcessDocuments(process: statements, files: []))
        let noKey = KnownProcess(id: "x", name: "x", item: "x", items: "x", documentPhrases: ["x"], tableWords: [],
                                 fields: [.init("A")], steps: [], canFinish: true)
        XCTAssertThrowsError(try ProcessDocuments(process: noKey, files: [dir.appendingPathComponent("a.pdf")]))
    }

    // MARK: Layouts

    func testLayouts() {
        let expected = ["COM-1", "Nordlicht Nord", "Nov 2026", "€5.00"]
        let head = "COMMISSION   STATEMENT"
        XCTAssertEqual(values([head, "Statement no. COM-1", "Insurer   Nordlicht Nord", "Period November 2026", "Commission due € 5.00"]), expected)
        XCTAssertEqual(values([head, "Statement no.", "COM-1", "Insurer:", "Nordlicht Nord", "Period", "11/2026", "Commission", "5,00 EUR"]), expected)
        XCTAssertEqual(values([head, "Statement no.: COM-1 Insurer: Nordlicht Nord", "Period: 2026-11 Commission: €5.00"]), expected)
        XCTAssertEqual(values([head, "Statement no. COM-1 Insurer Nordlicht Nord Period Nov 2026 Commission €5.00"]), expected)
        XCTAssertEqual(values([head, "Statement no. Insurer Period Commission", "COM-1 Nordlicht Nord November 2026 € 5.00"]), expected)
        XCTAssertEqual(values([head, "Statement no.", "Insurer", "Period", "Commission", "COM-1", "Nordlicht Nord", "Nov 2026", "€5.00"]), expected)
        XCTAssertEqual(values([head, "Statement no. ..... COM-1", "Insurer:Nordlicht Nord", "Period : Nov. 2026", "Commission .... €5.00"]), expected)
    }

    func testTablesAndSentencesAddNothing() {
        XCTAssertEqual(values(good + ["Commission 2026", "Commission is paid after ten days.", "Commission Policy Customer",
                                      "Period of notice is four weeks.", "Insurer pays the amount in December.", "Previous statement: COM-0",
                                      "Total commission €9.00", "Commission: €5.00"]),
                       ["COM-1", "Nordlicht", "Nov 2026", "€5.00"])
    }

    func testNeverGuesses() {
        func with(_ line: String, for start: String) -> [String] { good.map { $0.hasPrefix(start) ? line : $0 } }
        XCTAssertEqual(reason(good + ["Commission: €6.00"]), "two values for Commission")
        XCTAssertEqual(reason(good + ["Reference COM-9"]), "two values for Statement")
        XCTAssertEqual(reason(good.filter { !$0.hasPrefix("Period") }), "no Period")
        XCTAssertEqual(reason(with("Commission: 1.240", for: "Commission:")), "Commission is unclear")
        XCTAssertEqual(reason(with("Commission EUR 1.240", for: "Commission:")), "Commission is unclear")
        XCTAssertEqual(reason(with("Commission: -€5.00", for: "Commission:")), "Commission is unclear")
        XCTAssertEqual(reason(with("Period: Q4 2026", for: "Period")), "Period is unclear")
        XCTAssertEqual(reason(with("Period 15.11.2026 - 14.12.2026", for: "Period")), "Period is unclear")
        XCTAssertEqual(reason(with("Insurer: Nordlicht Broker: Lena", for: "Insurer")), "Insurer is unclear")
        XCTAssertEqual(reason(with("Insurer: " + String(repeating: "N", count: 300), for: "Insurer")), "Insurer is unclear")
        XCTAssertEqual(reason(["The commission for this statement"]), "another kind of document")
        XCTAssertEqual(reason(["Commission statement", "Statement Insurer Period Commission", "COM-1 Nordlicht Nov 2026 €5.00",
                               "COM-2 Nordlicht Nov 2026 €6.00"]), "two values for Statement")
    }

    // MARK: One way to write it

    func testAmounts() {
        for text in ["€1,240.00", "1.240,00 EUR", "EUR 1,240.00", "€ 1.240,00", "1240,00 €", "1 240,00 EUR", "1240 EUR"] {
            XCTAssertEqual(WrittenValue.amount(text), "€1,240.00", text)
        }
        XCTAssertEqual(WrittenValue.amount("860,50"), "860.50")
        XCTAssertEqual(WrittenValue.amount("CHF 1234567.89"), "CHF 1,234,567.89")
        for text in ["1.240", "€1,240", "€ 1.240 EUR", "$5.00 EUR", "12 %", "", "EUR", "-5.00", "€5.00 net"] {
            XCTAssertNil(WrittenValue.amount(text), text)
        }
    }

    func testMonths() {
        for text in ["November 2026", "nov. 2026", "11/2026", "11.2026", "2026-11", "01.11.2026 - 30.11.2026", "01.11.2026–30.11.2026",
                     "2026-11-01 - 2026-11-30", "1 November 2026 to 30 November 2026"] {
            XCTAssertEqual(WrittenValue.month(text), "Nov 2026", text)
        }
        XCTAssertEqual(WrittenValue.month("März 2026"), "Mar 2026")
        XCTAssertEqual(WrittenValue.month("01.02.2028 bis 29.02.2028"), "Feb 2028")
        for text in ["2026", "13/2026", "November", "30.11.2026", "01.11.2026 - 29.11.2026", "01.11.2026 - 31.12.2026", "Q4 2026", "11/26"] {
            XCTAssertNil(WrittenValue.month(text), text)
        }
    }

    func testDays() {
        for text in ["3 November 2026", "3. November 2026", "November 3, 2026", "03.11.2026", "2026-11-03"] {
            XCTAssertEqual(WrittenValue.day(text), "2026-11-03", text)
        }
        XCTAssertEqual(WrittenValue.day("17/11/2026"), "2026-11-17")
        for text in ["03/11/2026", "31.11.2026", "November 2026", "3.11.26"] { XCTAssertNil(WrittenValue.day(text), text) }
    }
}
