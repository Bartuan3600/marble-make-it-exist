import XCTest
@testable import PipCore

/// Telling Eti what to do when nothing is offered. Every name here is made up.
final class SpokenWorkTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let rows = [["CS-1", "Nordlicht Versicherung", "November 2026", "1.240,00"],
                        ["CS-2", "Alpenrose", "November 2026", "980,00"],
                        ["CS-3", "Meridian Mutual", "November 2026", "2.015,50"]]
    private let statement = "Commission statement\nStatement no.: CS-1\nInsurer: Nordlicht\nPeriod: November 2026\nCommission: 10"
    private let invoice = "Invoice\nInvoice no.: INV-7\nSupplier: Fern Press\nDate: 1 Dec 2026\nAmount: 10"

    private func ids(_ text: String) -> [String]? {
        guard case .named(let all) = SpokenWork(text).what else { return nil }
        return all.map(\.id)
    }

    func testPointingAtTheScreen() {
        for text in ["Log these", "log these please.", "Hey Eti, take over", "Can you do this for me?", "Finish it", "fill in the rest",
                     "Do it", "Enter them into the table", "start again", "Okay, log all of them"] {
            XCTAssertEqual(SpokenWork(text).what, .onScreen, text)
            XCTAssertNil(SpokenWork(text).change, text)
        }
    }

    func testNamingTheWork() {
        XCTAssertEqual(ids("Log the commission statements"), ["commission-statements"])
        XCTAssertEqual(ids("Commission statements, please"), ["commission-statements"])
        XCTAssertEqual(ids("log the invoices"), ["supplier-invoices"])
        XCTAssertEqual(ids("Handle the payment reminders"), ["payment-reminders"])
        XCTAssertEqual(Set(ids("log these statements") ?? []), ["commission-statements", "bank-statements"])
    }

    func testOtherRequestsStartNothing() {
        for text in ["Book me a flight", "Send the invoices to Anna", "Don’t log these", "delete all invoices", "What is this?",
                     "How do I log an invoice?", "Anna called about the invoice", "nice weather", "", "Pay the invoices",
                     String(repeating: "log ", count: 100)] {
            XCTAssertEqual(SpokenWork(text).what, .unknown, text)
        }
        XCTAssertEqual(SpokenWork("Never mind.").what, .nothing)
    }

    func testAChangeComesAlong() {
        for (text, change) in [("log these but leave out Meridian", "leave out Meridian"),
                               ("Log these, except for Meridian.", "leave out Meridian"),
                               ("log the statements without Meridian please", "leave out Meridian"),
                               ("log these and leave Meridian out", "leave out Meridian"),
                               ("log these and skip the last one", "skip the last one"),
                               ("log only Nordlicht", "only Nordlicht"), ("Only log Nordlicht", "only Nordlicht")] {
            XCTAssertEqual(SpokenWork(text).change, change, text)
            XCTAssertNotEqual(SpokenWork(text).what, .unknown, text)
        }
    }

    func testANameOnARowNarrows() {
        XCTAssertEqual(SpokenWork("log the Nordlicht statement").change(for: rows), "only Nordlicht", "spelled as on the row")
        XCTAssertNil(SpokenWork("log the November statements").change(for: rows), "every row is from November")
        XCTAssertNil(SpokenWork("log these").change(for: rows))
        XCTAssertEqual(SpokenWork("log the Zurich statement").change(for: rows), "only zurich", "asks, never takes all")
        XCTAssertNil(SpokenWork("log the commission statement").change(for: rows))
        XCTAssertTrue(SpokenWork("log Nordlicht").fits(rows))
        XCTAssertFalse(SpokenWork("log my hours").fits(rows), "not this work")
    }

    func testNamesInAnOffer() {
        let preview = TablePreview(destination: "d", headers: ["Statement", "Insurer", "Period", "Commission"], rows: rows.enumerated().map {
            .init(caseID: $1[0], label: $1[1], range: "A\($0 + 2):D\($0 + 2)", values: $1)
        })
        func left(_ text: String) -> [String]? { preview.named(text)?.rows.map(\.caseID) }
        XCTAssertEqual(left("leave out Meridian"), ["CS-1", "CS-2"])
        XCTAssertEqual(left("Only Alpen Rose"), ["CS-2"], "speech splits names")
        XCTAssertEqual(left("only Alpine Rose"), ["CS-2"], "misheard by two letters")
        XCTAssertEqual(left("only Nordlicht and the Meridian one"), ["CS-1", "CS-3"])
        XCTAssertEqual(left("skip CS-1"), ["CS-2", "CS-3"])
        XCTAssertEqual(preview.named("skip CS-1")?.rows.map(\.range), ["A2:D2", "A3:D3"], "the free rows fill from the top")
        for text in ["leave out Zurich", "leave out Meridian and Zurich", "only 2026", "leave out November", "only November", "skip it", "Meridian"] {
            XCTAssertNil(left(text), text)
        }
    }

    func testTheNamedKindFindsItsDocument() {
        func document(_ name: String, _ text: String, _ ago: TimeInterval) -> ActivitySignal {
            ActivitySignal(at: now - ago, bundleID: "com.apple.Preview", what: .document(file: URL(fileURLWithPath: "/tmp/\(name)"), text: text))
        }
        let seen = [document("a.pdf", statement, 40), document("b.pdf", invoice, 5)]
        func found(_ text: String, _ signals: [ActivitySignal]) -> String? {
            guard case .known(let match) = ProcessMatcher.recognise(signals, for: SpokenWork(text), now: now) else { return nil }
            return match.document?.lastPathComponent
        }
        XCTAssertEqual(found("log these", seen), "b.pdf")
        XCTAssertEqual(found("log the statements", seen), "a.pdf", "the kind that was named, also when it is not the newest")
        XCTAssertNil(found("log the statements", [seen[1]]))
        XCTAssertNil(found("book a flight", seen))
    }
}
