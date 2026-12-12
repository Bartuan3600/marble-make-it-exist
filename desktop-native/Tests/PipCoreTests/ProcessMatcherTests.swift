import XCTest
@testable import PipCore

/// The library and the matcher (#119). Every document, company and number here is made up.
final class ProcessMatcherTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let logHeaders = ["Statement", "Insurer", "Period", "Commission"]

    private func document(_ text: String, _ name: String = "Nordlicht.pdf", ago: TimeInterval = 10) -> ActivitySignal {
        ActivitySignal(at: now - ago, bundleID: "com.apple.Preview",
                       what: .document(file: URL(fileURLWithPath: "/tmp/\(name)"), text: text))
    }

    private func table(_ name: String, _ headers: [String], ago: TimeInterval = 2) -> ActivitySignal {
        ActivitySignal(at: now - ago, bundleID: "com.apple.iWork.Numbers", what: .table(name: name, headers: headers))
    }

    private func window(_ title: String, ago: TimeInterval = 1) -> ActivitySignal {
        ActivitySignal(at: now - ago, bundleID: "com.apple.Preview", what: .window(title: title))
    }

    private func recognise(_ signals: ActivitySignal...) -> Recognition { ProcessMatcher.recognise(signals, now: now) }

    private func match(_ recognition: Recognition) -> ProcessMatch? {
        guard case let .known(match) = recognition else { return nil }
        return match
    }

    private func assertKnown(_ id: String, _ text: String, line: UInt = #line) {
        let found = recognise(document(text))
        XCTAssertEqual(match(found)?.process.id, id, "\(found)", line: line)
    }

    private func assertAsks(_ id: String, _ text: String, line: UInt = #line) {
        guard case let .unsure(all) = recognise(document(text)) else { return XCTFail("no question", line: line) }
        XCTAssertEqual(all.map(\.id), [id], line: line)
    }

    private func assertQuiet(_ signals: ActivitySignal..., line: UInt = #line) {
        let found = ProcessMatcher.recognise(signals, now: now)
        XCTAssertEqual(found, .nothing, line: line)
    }

    private let statement = """
        Nordlicht Versicherung
        Commission statement
        Statement no.: NL-2041
        Insurer: Nordlicht Versicherung
        Period: November 2026
        Commission due: 1,240.50 EUR
        """
    private let invoice = """
        Birch Office Supplies
        INVOICE
        Invoice no.: B-310
        Supplier: Birch Office Supplies
        Invoice date: 3 December 2026
        Total: 120.00 EUR
        """

    // MARK: Library

    func testTheLibraryIsSane() {
        let all = ProcessLibrary.all
        XCTAssertEqual(all.count, 10)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        XCTAssertEqual(Set(all.map(\.name)).count, all.count)
        XCTAssertEqual(all.filter(\.canFinish).map(\.id), ["commission-statements", "supplier-invoices"])
        let phrases = all.flatMap { $0.documentPhrases.map(KnownProcess.Field.plain) }
        XCTAssertEqual(Set(phrases).count, phrases.count, "a phrase names one kind of document")
        for process in all {
            XCTAssertEqual(process.fields.filter(\.isKey).count, 1, process.id)
            XCTAssertFalse(process.documentPhrases.isEmpty, process.id)
            XCTAssertTrue((3...4).contains(process.steps.count), process.id)
            for field in process.fields {
                for label in [field.name] + field.aliases {
                    XCTAssertFalse(KnownProcess.Field.plain(label).isEmpty, "\(process.id): \(label)")
                    XCTAssertEqual(process.field(for: label)?.name, field.name, "\(process.id): \(label)")
                }
            }
            XCTAssertNotNil(process.columns(for: process.fields.map(\.name)), process.id)
            XCTAssertEqual(process.canFinish, process.steps.contains { $0.owner == .eti }, process.id)
        }
        for process in all where process.canFinish {
            XCTAssertEqual(process.steps.map(\.work), [.readDocuments, .fillTable, .draftMail, .person], process.id)
        }
    }

    // MARK: Known work

    func testStatementAndLogGiveAMatchWithReasonsAndColumns() throws {
        let found = try XCTUnwrap(match(recognise(document(statement), table("Commission log", logHeaders), window("Log"))))
        XCTAssertEqual(found.process.id, "commission-statements")
        XCTAssertEqual(found.document?.lastPathComponent, "Nordlicht.pdf")
        XCTAssertEqual(found.columns?.map(\.destination), logHeaders)
        XCTAssertEqual(found.reasons, ["Open: Nordlicht.pdf, a commission statement",
                                       "Commission log has the same 4 columns"])
    }

    func testReasonsHaveNoValuesAndNoPercentages() throws {
        for text in [statement, invoice] {
            let reasons = try XCTUnwrap(match(recognise(document(text, "a.pdf")))).reasons
            XCTAssertTrue((2...3).contains(reasons.count))
            for value in ["NL-2041", "1,240", "November", "B-310", "120.00", "Birch", "%"] {
                XCTAssertFalse(reasons.joined().contains(value), value)
            }
        }
    }

    func testInvoiceGetsItsOwnName() { assertKnown("supplier-invoices", invoice) }

    func testGermanStatement() throws {
        let text = """
            Bergblick Versicherungen · Musterweg 1
            PROVISIONSABRECHNUNG November 2026
            Abrechnungsnr. 2026-118
            Gesellschaft Bergblick Versicherungen
            Zeitraum November 2026
            Auszahlungsbetrag 980,00 €
            """
        let german = table("Provisionen 2026", ["Abrechnungsnummer", "Versicherer", "Monat", "Provision"])
        let found = try XCTUnwrap(match(recognise(document(text), german)))
        XCTAssertEqual(found.process.id, "commission-statements")
        XCTAssertEqual(found.columns?.map(\.source), logHeaders)
    }

    func testGermanInvoiceWithAccentsWrittenApart() {
        assertKnown("supplier-invoices", """
            Rechnung
            Rechnungsnummer: 77-12
            Verka\u{0308}ufer: Birkenhof Büro
            Rechnungsdatum: 01.12.2026
            """)
    }

    func testStatementWithOtherLabelsAndValuesOnTheNextLine() {
        assertKnown("commission-statements", """
            Commission Statement
            Reference
            CB-77
            Carrier
            Cobalt Insurance
            Month
            November 2026
            """)
    }

    func testStatementInWideColumns() {
        assertKnown("commission-statements",
                    "Cobalt Insurance    Commission statement\nStatement number   CB-8      Month   November\nPayout    88.00")
    }

    func testInvoiceWithTheNumberInTheTitleAndAHeaderRow() {
        assertKnown("supplier-invoices", "Elm Repairs\nInvoice E-14\nDate 4 December 2026\nTotal 60.00")
        assertKnown("supplier-invoices", "Tax invoice\nInvoice Supplier Date Amount\nE-14 Elm Repairs 4 Dec 60.00")
    }

    func testStatementWithoutATitleNeedsMoreLabels() {
        let letter = "Please find your commission statement for November below.\nStatement no.: 7\nInsurer: Nordlicht\n"
        assertQuiet(document(letter))
        assertKnown("commission-statements", letter + "Commission: 12.00")
    }

    func testTheOthersAreNamedButNotFinished() throws {
        let samples = [
            ("delivery-notes", "Delivery note\nDelivery note no.: 5\nOrder no.: 9\nDelivery date: 2 Dec"),
            ("travel-expenses", "Expense report\nReport no.: 12\nEmployee: A. Sample\nTotal: 300.00"),
            ("purchase-orders", "Purchase order\nPO number: 88\nVendor: Elm Repairs\nOrder date: 1 Dec"),
            ("contract-renewals", "Contract renewal\nContract no.: 3\nEnd date: 31 Dec 2026"),
            ("claims", "Schadenmeldung\nSchadennummer: 41\nVersicherungsnehmer: A. Muster"),
            ("new-hires", "New hire form\nEmployee: A. Sample\nStart date: 1 Jan 2027"),
            ("bank-statements", "Kontoauszug\nAuszugsnr.: 11\nIBAN: DE00 0000\nSaldo: 5,00"),
        ]
        for (id, text) in samples {
            assertKnown(id, text)
            XCTAssertEqual(match(recognise(document(text)))?.process.canFinish, false)
        }
        XCTAssertEqual(match(recognise(document(samples[1].1)))?.reasons.first, "Open: Nordlicht.pdf, an expense report")
    }

    func testALongDocumentIsFast() {
        let page = String(repeating: "The premium of each policy and the invoice of the month are listed here.\n", count: 60)
        let long = statement + "\n" + String(repeating: page, count: 20)
        let start = Date()
        assertKnown("commission-statements", long)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    // MARK: Look-alikes

    func testAPaymentReminderIsNotAnInvoice() {
        assertKnown("payment-reminders", """
            Payment reminder for invoice B-310
            Invoice no.: B-310
            Supplier: Birch Office Supplies
            Invoice date: 3 November 2026
            Due date: 3 December 2026
            Amount due: 120.00
            """)
    }

    func testADeliveryNoteIsNotAnInvoice() {
        let note = "Delivery note\nDelivery note no.: L-5\nInvoice no.: B-310\nSupplier: Birch\nDate: 2 Dec\nTotal: 4 boxes"
        assertKnown("delivery-notes", note)
        XCTAssertNil(match(recognise(document(note), table("Invoice log", ["Invoice", "Supplier", "Date", "Amount"])))?.columns)
    }

    func testABankStatementIsNotACommissionStatement() {
        assertKnown("bank-statements", """
            Bank statement
            Statement no.: 11
            Account: 00 11 22
            Period: November 2026
            Commission: 4.00
            """)
    }

    func testACommissionStatementThatNamesAnInvoiceStaysOne() {
        assertKnown("commission-statements", statement + "\nInvoice no.: 5\nDate: 1 Dec\nTotal: 9.00\nSupplier: Birch")
    }

    func testTwoTitlesAreATieUntilTheTableDecides() {
        let both = """
            Invoice / Delivery note
            Invoice no.: B-310
            Delivery note no.: L-5
            Supplier: Birch Office Supplies
            Date: 2 December 2026
            """
        guard case let .unsure(processes) = recognise(document(both)) else { return XCTFail("no tie") }
        XCTAssertEqual(processes.map(\.id), ["supplier-invoices", "delivery-notes"])
        let log = table("Invoice log", ["Invoice", "Supplier", "Date", "Amount"])
        XCTAssertEqual(match(recognise(document(both), log))?.process.id, "supplier-invoices")
        guard case .unsure = recognise(document(both), table("Invoice log", ["City", "Weather"])) else {
            return XCTFail("a foreign table decides nothing")
        }
    }

    // MARK: Quiet

    func testANewsletterAboutCommissionsIsQuiet() {
        assertQuiet(document("""
            Broker News
            How to read your commission statement
            Commission rates are rising again this year.
            Month by month, every insurer sends a commission statement.
            Insurer portals: what changes
            """))
        assertQuiet(document("Newsletter: commission statement\nReference: 12\nMonth: December\nCommission: more for all"))
    }

    func testAMailAboutAStatementIsQuiet() {
        assertQuiet(document("""
            From: Lena Sample
            To: Nordlicht Versicherung
            Subject: Commission statement November
            Statement no.: NL-2041
            Insurer: Nordlicht Versicherung
            Commission: 1,240.50
            """))
        assertQuiet(document("Hello Lena,\nthe commission statement is late.\nInsurer: Nordlicht\nMonth: November"))
    }

    func testAContractThatMentionsAnInvoiceIsQuiet() {
        assertQuiet(document("""
            Service contract
            Supplier: Elm Repairs
            Date: 1 December 2026
            5. Invoice
            The supplier sends one invoice every month. Invoice no. and date are required.
            Invoice no.: as agreed
            """))
    }

    func testOtherPapersAreQuiet() {
        assertQuiet(document("Credit note for invoice B-310\nInvoice no.: B-310\nDate: 3 Dec\nTotal: -20.00"))
        assertQuiet(document("Order confirmation\nInvoice no.: later\nSupplier: Elm\nDate: 3 Dec\nTotal: 20.00"))
        assertQuiet(document("Birthday lunch\nDate: 3 Dec\nTotal: 8 people"))
        assertQuiet(document("Invoices explained\nAn invoice has a date, a supplier and an amount."))
        assertQuiet(document(""))
    }

    func testAClearTitleWithTooFewLabelsIsAQuestion() {
        assertAsks("commission-statements", "Commission statement\nInsurer: Nordlicht")
        assertAsks("commission-statements", "COMMISSION STATEMENT\nCommission Statement\nReference: 4")
        assertAsks("supplier-invoices", "Invoice\nDate: 3 Dec\nTotal: 20.00")
        assertQuiet(document("Commission statement\nSee you on Monday"))
    }

    func testATitleAboutAKindOfPaperIsNoQuestion() {
        assertQuiet(document("Travel expenses policy\nTotal: no more than 900.00"))
        assertQuiet(document("Expense report template\nEmployee: your name"))
        assertQuiet(document("How to read an invoice\nDate: on the right"))
        assertQuiet(document("What a commission statement says\nPeriod: the month\nCommission: your money\nBroker: you"))
        assertQuiet(document("Reminder\nTeam lunch\nAmount due: 5.00"))
        assertQuiet(document("Reminder: team lunch\nDate: 3 Dec\nTotal: 8 people"))
    }

    // MARK: Statements without a number

    func testAStatementWithoutANumberNeedsALabelOfItsTrade() {
        let bare = "Commission statement\nPeriod: November 2026\nCommission: 5.00"
        assertAsks("commission-statements", bare)
        assertKnown("commission-statements", bare + "\nBroker: Elm Partners")
        assertKnown("commission-statements", "Provisionsabrechnung\nMonat: November 2026\nProvision: 5,00\nVermittler: Ulme GmbH")
        assertKnown("commission-statements", "Provisionsabrechnung November 2026\nProvision: 5,00\nMaklernummer 12")
        assertAsks("commission-statements", bare + "\nBroker of the year: to be named")
        assertQuiet(document("Commission plan\nPeriod: 2027\nCommission: 5 %\nBroker: all"))
        assertQuiet(document("Period: November 2026\nCommission: 5.00\nBroker: Elm, the commission statement follows"))
    }

    // MARK: Reminders and corrected invoices

    func testOtherTitlesOfAReminder() {
        let body = "\nInvoice no.: B-310\nInvoice date: 3 October 2026\nSupplier: Birch\nTotal due: 120.00"
        for title in ["Reminder", "2nd Reminder", "Final reminder", "Final notice", "Account overdue", "Letzte Zahlungsaufforderung",
                      "Second notice: overdue account", "Reminder: invoice B-310 is not paid", "OVERDUE", "Reminder 3",
                      "Reminder of your unpaid invoice"] {
            assertKnown("payment-reminders", "Birch Office Supplies\n" + title + body)
        }
        for line in ["Reminder fee 5.00", "A reminder costs 5.00", "Overdue invoices cost interest"] {
            assertKnown("supplier-invoices", "Birch Office Supplies\n" + line + body)
            assertKnown("supplier-invoices", "Invoice" + body + "\n" + line)
        }
    }

    func testACancelledOrCreditedInvoiceIsQuiet() {
        for line in ["This document cancels and credits our invoice B-300.", "It reverses invoice B-300",
                     "Hiermit stornieren wir die Rechnung B-300.", "Die Rechnung B-300 wird storniert."] {
            assertQuiet(document(invoice + "\n" + line))
        }
        for title in ["Stornorechnung", "Rechnungskorrektur (Storno)", "Refund", "Remittance advice", "Zahlungsavis", "Credit memo"] {
            assertQuiet(document(title + "\n" + invoice.replacingOccurrences(of: "Invoice\n", with: "")))
        }
        for line in ["API credits 500", "Orders can be cancelled before Friday.", "No refund after 14 days", "Please pay the invoice on time.",
                     "Wird die Rechnung nicht bezahlt, stornieren wir den Auftrag."] {
            assertKnown("supplier-invoices", invoice + "\n" + line)
        }
    }

    func testTheHeadOfAColumnIsNotATitle() {
        assertKnown("supplier-invoices", "INVOICE NO\nDATE\nB-310\n03/12/2026\nBIRCH\nTOTAL\n120.00")
        assertQuiet(document("INVOICE NO\nB-310\nTOTAL\n120.00"))
    }

    func testPartsOfWordsDoNotCount() {
        assertQuiet(document("Invoiced items\nInvoicenumbers: 4\nSupplier: Elm\nDate: 3 Dec\nTotal: 20.00"))
    }

    func testATableAloneIsQuiet() {
        assertQuiet(table("Commission log", logHeaders))
        assertQuiet(table("Commission log", logHeaders), window("Commission statement Nordlicht.pdf"))
    }

    func testWindowTitlesAloneAreQuiet() {
        assertQuiet(window("Commission statement NL-2041"), window("Invoice B-310"))
        assertQuiet()
    }

    func testAFileNameIsNotEvidence() {
        assertQuiet(document("Notes for Monday", "Commission statement.pdf"), table("Commission log", logHeaders))
    }

    /// The sample PDFs as PDFKit reads them, not typed text.
    func testTheSamplePDFsAreToldApart() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures/statements")
        func seen(_ name: String, _ headers: [String]) throws -> Recognition {
            let file = folder.appendingPathComponent(name)
            let text = try XCTUnwrap(OpenedPDF.Version(of: file).flatMap(OpenedPDF.text(of:)), name)
            let now = Date()
            return ProcessMatcher.recognise([
                ActivitySignal(at: now, bundleID: "com.apple.Preview", what: .document(file: file, text: text)),
                ActivitySignal(at: now, bundleID: "com.apple.Numbers", what: .table(name: "Log", headers: headers)),
            ], now: now)
        }
        for name in ["Nordlicht.pdf", "Alpenrose.pdf", "Hafenblick.pdf", "Meridian.pdf"] {
            XCTAssertEqual(match(try seen(name, logHeaders))?.process.id, "commission-statements", name)
            XCTAssertNotNil(match(try seen(name, logHeaders))?.columns, name)
        }
        for name in ["invoices/INV-301.pdf", "invoices/INV-302.pdf"] {
            XCTAssertEqual(match(try seen(name, ["Invoice", "Supplier", "Date", "Amount"]))?.process.id, "supplier-invoices", name)
            XCTAssertNil(match(try seen(name, logHeaders))?.columns, "An invoice never goes into the commission log")
        }
        XCTAssertEqual(try seen("Office party notes.pdf", logHeaders), .nothing)
    }

    func testAForeignTableGivesNoColumnsAndNoReason() throws {
        for headers in [["City", "Weather"], logHeaders + ["Mood"], ["Insurer", "Commission"], []] {
            let found = try XCTUnwrap(match(recognise(document(statement), table("Commission log", headers))))
            XCTAssertNil(found.columns)
            XCTAssertEqual(found.reasons.count, 2)
        }
    }

    func testPartOfTheColumnsIsSaidHonestly() throws {
        let found = try XCTUnwrap(match(recognise(document(statement), table("", ["Commission", "Statement"]))))
        XCTAssertEqual(found.reasons.last, "The open table has 2 matching columns")
    }

    // MARK: Time

    func testOldAndFutureSignalsAreIgnored() {
        assertQuiet(document(statement, ago: 91))
        assertQuiet(document(statement, ago: -1))
        XCTAssertNotNil(match(recognise(document(statement, ago: 90))))
        XCTAssertNil(match(recognise(document(statement), table("Commission log", logHeaders, ago: 120)))?.columns)
        XCTAssertEqual(ProcessMatcher.recognise([document(statement, ago: 10)], now: now, window: 5), .nothing)
    }

    func testTheNewestDocumentDecidesInAnyOrder() {
        let old = document(statement, ago: 40), new = document(invoice, "Birch.pdf", ago: 5)
        for signals in [[old, new], [new, old]] {
            let found = match(ProcessMatcher.recognise(signals, now: now))
            XCTAssertEqual(found?.process.id, "supplier-invoices")
            XCTAssertEqual(found?.document?.lastPathComponent, "Birch.pdf")
        }
    }

    func testEvidenceOfTwoDocumentsIsNotMixed() {
        assertQuiet(document("Commission statement", ago: 20),
                    document("Statement no.: 4\nInsurer: Nordlicht\nCommission: 5.00", "b.pdf", ago: 10))
        assertQuiet(document(statement, ago: 20), document("Lunch menu", "menu.pdf", ago: 10))
    }
}
