import XCTest
@testable import PipCore

/// The summary mail after a fill: only verified rows, sums in cents, and a link that opens it unsent.
final class MailSummaryTests: XCTestCase {
    private let process = KnownProcess(
        id: "commission", name: "Log commission statements", item: "commission statement", items: "commission statements",
        documentPhrases: ["Commission statement"], tableWords: ["commission"],
        fields: [.init("Statement no.", aliases: ["Abrechnungsnr."], isKey: true), .init("Partner"),
                 .init("Period"), .init("Commission", aliases: ["Provision"])],
        steps: [], canFinish: true)
    private let headers = ["Statement no.", "Partner", "Period", "Commission"]
    private let docs = [["CS-1", "Nordlicht", "November 2026", "€1,240.00"], ["CS-2", "Fern Press", "November 2026", "€860.50"],
                        ["CS-3", "Müller & Söhne", "November 2026", "€2,315.00"], ["CS-4", "Ochre", "November 2026", "€640.00"]]

    private final class Memory: TableWriter, @unchecked Sendable {
        var state: TableState
        var failsAt: Int?
        init(_ state: TableState, failsAt: Int? = nil) { self.state = state; self.failsAt = failsAt }
        func read() throws -> TableState { state }
        func replace(row: Int, expected: TableState, with values: [String]) throws {
            guard state == expected, row != failsAt else { throw CocoaError(.fileWriteUnknown) }
            state.rows[row - 2] = values
        }
    }

    /// A real run. The first source row is the example the person already logged.
    private func run(_ rows: [[String]], headers: [String]? = nil, target: [String]? = nil, failsAt: Int? = nil,
                     stopAfter: Int? = nil, limit: AmountLimit? = nil, names: [String] = []) async throws -> TableRun {
        let headers = headers ?? self.headers
        let example = ["CS-0"] + headers.dropFirst().map { "Old \($0)" }
        let source = Memory(TableState(documentID: "/tmp/S.numbers", sheet: "S", table: "Statements", headers: headers,
                                       rows: [example] + rows))
        let empty = Array(repeating: "", count: headers.count)
        let log = Memory(TableState(documentID: "/tmp/L.numbers", sheet: "S", table: "Log", headers: target ?? headers,
                                    rows: [example] + Array(repeating: empty, count: rows.count + 1)), failsAt: failsAt)
        let batch = TableBatch(table: log, source: source, key: headers[0], limit: { limit }, names: { names }, today: { "2026-12-12" })
        let prepared = await batch.prepare()
        let offer = try XCTUnwrap(prepared)
        let result = await batch.approve(offer.id) { run in
            if let stopAfter, run.preview.verifiedCount == stopAfter { await batch.stop(run.id) }
        }
        return try XCTUnwrap(result)
    }

    private func mail(_ run: TableRun) throws -> MailSummary { try XCTUnwrap(MailSummary(process: process, run: run)) }

    /// What a mail app reads from the link.
    private func decoded(_ url: URL) throws -> (to: String, subject: String, body: String) {
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "mailto")
        let items = parts.queryItems ?? []
        XCTAssertEqual(items.map(\.name), ["subject", "body"])
        return (parts.path, items[0].value ?? "", items[1].value ?? "")
    }

    func testAConflictIsLeftForThePersonToCheck() async throws {
        let wrong = ["CS-2", "Fern Press", "November 2026", "€861.50"], blank = ["", "", "", ""]
        let source = Memory(TableState(documentID: "/tmp/S", sheet: "S", table: "Statements", headers: headers, rows: docs))
        let log = Memory(TableState(documentID: "/tmp/L.numbers", sheet: "S", table: "Log", headers: headers,
                                    rows: [wrong, blank, blank, blank]))
        let batch = TableBatch(table: log, source: source, key: headers[0],
                               mapping: headers.map { .init(source: $0, destination: $0) }, today: { "a" })
        let offer = await batch.observe()
        let done = await batch.approve(try XCTUnwrap(offer).id)
        let mail = try mail(try XCTUnwrap(done))
        XCTAssertEqual(mail.subject, "3 commission statements logged for November 2026")
        XCTAssertTrue(mail.body.contains("Total: €4,195.00"), mail.body)
        XCTAssertTrue(mail.body.hasSuffix("Left for me to check: CS-2."), mail.body)
        XCTAssertEqual(log.state.rows[0], wrong)
    }

    func testFourRows() async throws {
        let mail = try mail(try await run(docs))
        XCTAssertEqual(mail.subject, "4 commission statements logged for November 2026")
        XCTAssertEqual(mail.body, """
            Hello,

            I logged 4 commission statements for November 2026.

            CS-1 · Nordlicht · €1,240.00
            CS-2 · Fern Press · €860.50
            CS-3 · Müller & Söhne · €2,315.00
            CS-4 · Ochre · €640.00

            Total: €5,055.50
            """)
    }

    func testOneRow() async throws {
        let mail = try mail(try await run([docs[0]]))
        XCTAssertEqual(mail.subject, "1 commission statement logged for November 2026")
        XCTAssertTrue(mail.body.contains("I logged 1 commission statement for November 2026."))
        XCTAssertTrue(mail.body.hasSuffix("CS-1 · Nordlicht · €1,240.00\n\nTotal: €1,240.00"))
    }

    func testDifferentPeriodsStayInTheirRows() async throws {
        var rows = docs
        rows[1][2] = "October 2026"
        let mail = try mail(try await run(rows))
        XCTAssertEqual(mail.subject, "4 commission statements logged")
        XCTAssertTrue(mail.body.contains("CS-2 · Fern Press · October 2026 · €860.50"))
    }

    func testTheSumIsExactOrMissing() {
        XCTAssertEqual(MailSummary.total(["€1,240.00", "€860.50", "€2,315.00", "€640.00"]), "€5,055.50")
        XCTAssertEqual(MailSummary.total(Array(repeating: "€0.10", count: 1003)), "€100.30")
        XCTAssertEqual(MailSummary.total(["1.240,05 €", "860,02 €"]), "€2,100.07")
        XCTAssertEqual(MailSummary.total(["€999,999.99", "€0.01"]), "€1,000,000.00")
        XCTAssertEqual(MailSummary.total(["1240.00", "860.50"]), "2,100.50")
        for amounts in [["€1.00", "$1.00"], ["€1.00", "1.00"], ["€1.00", "to follow"], ["€1.00", ""], ["€1.000"], ["-€5.00"], []] {
            XCTAssertNil(MailSummary.total(amounts), "\(amounts)")
        }
    }

    func testNoTotalForMixedCurrenciesOrAnUnreadableAmount() async throws {
        for odd in ["$860.50", "to follow"] {
            var rows = docs
            rows[1][3] = odd
            let mail = try mail(try await run(rows))
            XCTAssertFalse(mail.body.contains("Total"), odd)
            XCTAssertTrue(mail.body.contains("CS-2 · Fern Press · \(odd)"), odd)
        }
        // The currency in its own column.
        let rows = [["CS-1", "Nordlicht", "1,240.00", "EUR"], ["CS-2", "Fern Press", "860.50", "USD"]]
        let columns = ["Statement no.", "Partner", "Amount", "Currency"]
        let mixed = try mail(try await run(rows, headers: columns))
        XCTAssertFalse(mixed.body.contains("Total"))
        XCTAssertTrue(mixed.body.contains("CS-1 · Nordlicht · 1,240.00"))
    }

    func testOtherHeadersAndOrder() async throws {
        let rows = docs.map { [$0[0], $0[3], $0[2], $0[1]] }
        let mail = try mail(try await run(rows, headers: ["Nr", "Provision", "Monat", "Haus"], target: ["No", "Due", "When", "House"]))
        XCTAssertTrue(mail.body.contains("for November 2026."))
        XCTAssertTrue(mail.body.contains("CS-3 · Müller & Söhne · €2,315.00"))
        XCTAssertTrue(mail.body.hasSuffix("Total: €5,055.50"))
    }

    func testStoppedAfterTwo() async throws {
        let run = try await run(docs, stopAfter: 2)
        XCTAssertEqual(run.phase, .stopped)
        let mail = try mail(run)
        XCTAssertEqual(mail.subject, "2 commission statements logged for November 2026")
        XCTAssertFalse(mail.body.contains("CS-3 ·"))
        XCTAssertTrue(mail.body.hasSuffix("Total: €2,100.50\n\nNot logged yet: CS-3, CS-4."))
    }

    func testRowsLeftToThePerson() async throws {
        let mail = try mail(try await run(docs, limit: AmountLimit(unit: "€", value: 2000), names: ["Ochre"]))
        XCTAssertTrue(mail.body.hasSuffix("Total: €2,100.50\n\nLeft for me to check: CS-3, CS-4."), mail.body)
        var rows = docs
        rows[1][3] = "$860.50"
        let unclear = try self.mail(try await run(rows, limit: AmountLimit(unit: "€", value: 5000)))
        XCTAssertTrue(unclear.body.hasSuffix("Left for me to check: CS-2."), unclear.body)
    }

    func testAFailedRowIsNotCounted() async throws {
        let mail = try mail(try await run(docs, failsAt: 5))
        XCTAssertTrue(mail.body.hasSuffix("Total: €2,100.50\n\nNot confirmed in the log: CS-3.\nNot logged yet: CS-4."), mail.body)
    }

    func testNoVerifiedRowNoMail() async throws {
        let failed = try await run(docs, failsAt: 3)
        XCTAssertNil(MailSummary(process: process, run: failed))
    }

    func testTheLinkKeepsEveryCharacter() async throws {
        var rows = docs
        rows[0][1] = "Ä&B=C?#100% +ß \"x\"&bcc=a@b.c"
        let mail = try mail(try await run(rows))
        let url = try XCTUnwrap(mail.mailto(to: "büro+log@example.com?cc=x@y.z"))
        let read = try decoded(url)
        XCTAssertEqual(read.to, "büro+log@example.com?cc=x@y.z")
        XCTAssertEqual(read.subject, mail.subject)
        XCTAssertEqual(read.body, mail.body.replacingOccurrences(of: "\n", with: "\r\n"))
        let text = url.absoluteString
        XCTAssertTrue(text.contains("%0D%0A"))
        XCTAssertTrue(text.contains("%E2%82%AC1%2C240.00"))
        XCTAssertEqual(text.filter { $0 == "&" }.count, 1)
        XCTAssertFalse(text.contains("+"), "Some apps read + as a space")
        XCTAssertTrue(try XCTUnwrap(mail.mailto()).absoluteString.hasPrefix("mailto:?subject="))
    }

    func testALongListIsCutAndTheTotalStays() async throws {
        let rows = (1...400).map { ["CS-\($0)", "Müller & Söhne \($0)", "November 2026", "€10.01"] }
        let mail = try mail(try await run(rows))
        XCTAssertTrue(mail.body.contains("CS-400 ·"))
        let url = try XCTUnwrap(mail.mailto())
        XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, 8000)
        XCTAssertGreaterThan(url.absoluteString.utf8.count, 7800)
        let lines = try decoded(url).body.components(separatedBy: "\r\n")
        let shown = lines.filter { $0.hasPrefix("CS-") }.count
        XCTAssertGreaterThan(shown, 20)
        XCTAssertTrue(lines.contains("and \(400 - shown) more"))
        XCTAssertEqual(lines.last, "Total: €4,004.00")
        XCTAssertNil(mail.mailto(limit: 100))
    }
}
