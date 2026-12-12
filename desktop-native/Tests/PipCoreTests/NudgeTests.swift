import XCTest
@testable import PipCore

/// The quiet lines: Eti noticed something and cannot do it. Every document and number here is made up.
final class NudgeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let logHeaders = ["Statement", "Insurer", "Period", "Commission"]
    private let statement = """
        Commission statement
        Statement no.: NL-2041
        Insurer: Nordlicht Versicherung
        Period: November 2026
        Commission due: 1,240.50 EUR
        """
    private let delivery = """
        Delivery note
        Delivery note no.: D-77
        Supplier: Birch Office Supplies
        Delivery date: 3 December 2026
        """

    private func nudge(_ text: String, file: String = "a.pdf", tables: [(name: String, headers: [String])] = []) -> Nudge? {
        var signals = [ActivitySignal(at: now - 5, bundleID: "com.apple.Preview",
                                      what: .document(file: URL(fileURLWithPath: "/tmp/\(file)"), text: text))]
        signals += tables.map { ActivitySignal(at: now - 1, bundleID: "com.apple.iWork.Numbers", what: .table(name: $0.name, headers: $0.headers)) }
        return Nudge(ProcessMatcher.recognise(signals, now: now), in: signals, tables: tables)
    }

    private func process(_ id: String) throws -> KnownProcess { try XCTUnwrap(ProcessLibrary.all.first { $0.id == id }) }

    func testAnUnknownColumnIsNamed() {
        XCTAssertEqual(nudge(statement, tables: [("Commission log", logHeaders + ["Status"])])?.text,
                       "Commission log has a column I don't know: Status")
        XCTAssertEqual(nudge(statement, tables: [("Commission log", logHeaders + ["Status", "Notes"])])?.text,
                       "Commission log has columns I don't know: Status, Notes")
        XCTAssertEqual(nudge(statement, tables: [("Commission log", logHeaders + ["Status", "Notes", "Checked by"])])?.text,
                       "Commission log has 3 columns I don't know")
        XCTAssertEqual(nudge(statement, tables: [("Commission log", logHeaders + [""])])?.text,
                       "Commission log has a column without a name")
        // The columns are enough when the table has a plain name.
        XCTAssertEqual(nudge(statement, tables: [("Table 1", logHeaders + ["Status"])])?.text,
                       "Table 1 has a column I don't know: Status")
    }

    func testATableThatFitsOrIsSomethingElseIsQuiet() {
        XCTAssertNil(nudge(statement))
        XCTAssertNil(nudge(statement, tables: [("Commission log", logHeaders)]))
        // The log fits, and another table on the sheet comes after it.
        XCTAssertNil(nudge(statement, tables: [("Commission log", logHeaders), ("Commissions old", logHeaders + ["Status"])]))
        XCTAssertNil(nudge(statement, tables: [("Holidays", ["Name", "From", "To"])]))
        XCTAssertNil(nudge(statement, tables: [("Commission log", ["Insurer", "Period", "Commission", "Status"])]), "No ID")
        XCTAssertNil(nudge(statement, tables: [("Commission log", ["Statement", "Status"])]), "Only the ID")
        XCTAssertNil(nudge(statement, tables: [("Plan", ["Statement", "Insurer", "Owner", "Status", "Notes"])]), "Mostly something else")
    }

    func testWorkEtiCannotFinishIsNamed() throws {
        XCTAssertEqual(nudge(delivery)?.text, "Looks like a delivery note. I can't finish this yet.")
        for one in ProcessLibrary.all where !one.canFinish {
            let signal = ActivitySignal(at: now, bundleID: "x", what: .document(file: URL(fileURLWithPath: "/tmp/a.pdf"), text: ""))
            let line = Nudge(.known(ProcessMatch(process: one, reasons: [], document: nil, columns: nil)), in: [signal], tables: [])?.text
            XCTAssertEqual(line, "Looks like \(one.item.hasPrefix("e") ? "an" : "a") \(one.item). I can't finish this yet.")
            XCTAssertLessThanOrEqual(try XCTUnwrap(line).count, Nudge.longest)
        }
    }

    func testTwoKindsAreAQuestionWithoutAGuess() throws {
        let signal = ActivitySignal(at: now, bundleID: "x", what: .document(file: URL(fileURLWithPath: "/tmp/a.pdf"), text: ""))
        func text(_ ids: String...) throws -> String? {
            Nudge(.unsure(try ids.map(process)), in: [signal], tables: [])?.text
        }
        XCTAssertEqual(try text("supplier-invoices", "payment-reminders"), "Invoice or payment reminder? Not sure yet.")
        XCTAssertEqual(try text("commission-statements", "bank-statements"), "Commission statement or bank statement? Not sure yet.")
        XCTAssertEqual(try text("commission-statements", "bank-statements", "payment-reminders"), "Not sure yet what this document is.")
    }

    func testUnrelatedPapersAreQuiet() {
        for text in ["Office party\nFriday at 18:00\nBring a friend", "", "Newsletter\nCommission rates rise in 2027"] {
            XCTAssertNil(nudge(text, tables: [("Commission log", logHeaders + ["Status"])]), text)
        }
        XCTAssertNil(Nudge(.nothing, in: [], tables: []))
    }

    func testEachThingIsSaidOnce() throws {
        var book = NudgeBook()
        let first = try XCTUnwrap(nudge(delivery)), second = try XCTUnwrap(nudge(delivery, file: "b.pdf"))
        XCTAssertNil(book.next(first, free: true), "Not at first sight")
        XCTAssertEqual(book.next(first, free: true), first)
        for _ in 0..<3 { XCTAssertNil(book.next(first, free: true)) }
        XCTAssertNil(book.next(nil, free: true))
        XCTAssertNil(book.next(second, free: true))
        XCTAssertEqual(book.next(second, free: true), second)
        XCTAssertNil(book.next(first, free: true))
        XCTAssertNil(book.next(first, free: true), "Back at the first document: it was said")
    }

    func testALineWaitsWhileThePersonTypesOrAnOfferIsUp() throws {
        var book = NudgeBook()
        let line = try XCTUnwrap(nudge(statement, tables: [("Commission log", logHeaders + ["Status"])]))
        for _ in 0..<4 { XCTAssertNil(book.next(line, free: false)) }
        XCTAssertEqual(book.next(line, free: true), line)
        // The next statement and the same log: not again.
        let next = try XCTUnwrap(nudge(statement, file: "b.pdf", tables: [("Commission log", logHeaders + ["Status"])]))
        XCTAssertNil(book.next(next, free: true))
        XCTAssertNil(book.next(next, free: true))
    }
}
