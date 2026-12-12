import XCTest
@testable import PipCore

final class NativeReminderTests: XCTestCase {
    let offer = Samples.offer
    let finished = #"{"ok":true,"kind":"finished","verified_count":1}"#
    let undone = #"{"ok":true,"kind":"undone","verified_count":0}"#

    private func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testLaunchAndProbeArePrivateAndFailClosed() async throws {
        let http = FakeHTTP(replies: [(404, "{}"), (403, "{}"), (400, #"{"ok":false}"#)])
        let plan = BackendPlan(repo: URL(fileURLWithPath: "/tmp"), apiPort: 8042, feedPort: 8765,
                               apps: "Mail", paths: AppPaths())
        let client = try XCTUnwrap(NativeReminderAPI(port: plan.apiPort, http: http))
        let key = try XCTUnwrap(client.environment(for: plan)["PIP_REMINDER_TOKEN"])
        XCTAssertNil(plan.environment["PIP_REMINDER_TOKEN"])
        XCTAssertEqual(key.count, 64)
        XCTAssertTrue(key.allSatisfy(\.isHexDigit))
        XCTAssertNotEqual(key, NativeReminderAPI(port: plan.apiPort)?.environment(for: plan)["PIP_REMINDER_TOKEN"])
        for expected in [false, false, true] {
            let actual = await client.ready()
            XCTAssertEqual(actual, expected)
        }
        for request in http.requests {
            XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:8042/_native/reminder")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + key)
            XCTAssertTrue(try body(request).isEmpty)
        }
    }

    func testRetryPostsSameFactsWithoutCreatingTwiceThenUndoUsesOriginalOffer() async throws {
        let http = FakeHTTP(replies: [(503, "{}"), (200, finished), (200, undone)])
        let store = FakeReminderStore()
        let book = ReceiptBook(url: nil)
        let api = try XCTUnwrap(NativeReminderAPI(port: 8000, http: http))
        let service = ActionService(target: ReminderTarget(store: store), book: book, api: api)
        let saved = await service.save(offer: offer, forwarded: true, started: .now)
        guard case .saved(let receipt) = saved else { return XCTFail("wanted a verified save") }
        XCTAssertNil(receipt.pendingReport)
        XCTAssertEqual(store.createCalls, 1)
        let result = await service.undo(proposalID: offer.proposalID)
        XCTAssertEqual(result, .removed)
        XCTAssertEqual(store.deleteCalls, 1)
        XCTAssertEqual(http.requests.count, 3)
        guard http.requests.count == 3 else { return }
        XCTAssertEqual(http.requests[0].httpBody, http.requests[1].httpBody)
        for (request, kind) in zip(http.requests, ["finished", "finished", "undone"]) {
            let event = try body(request)
            XCTAssertEqual(event["kind"] as? String, kind)
            XCTAssertEqual(event["revision"] as? Int, offer.revision)
            XCTAssertEqual(event["offer_id"] as? String, offer.offerID)
            XCTAssertEqual(event["case_id"] as? String, offer.caseID)
            XCTAssertEqual(event["proposal_id"] as? String, offer.proposalID)
            XCTAssertEqual(event["item_id"] as? String, receipt.itemID)
            XCTAssertEqual(event["due_date"] as? String, offer.due.iso)
            XCTAssertEqual(event["verified"] as? Bool, true)
            XCTAssertEqual(event["elapsed_ms"] as? Int, kind == "finished" ? receipt.elapsedMS : nil)
            XCTAssertEqual(event.count, kind == "finished" ? 9 : 8)
        }
    }

    func testDeniedBeforeSaveReleasesReservationButUncertainSaveDoesNot() async throws {
        let http = FakeHTTP(replies: [(200, #"{"ok":true,"kind":"not_saved","verified_count":0}"#)])
        let store = FakeReminderStore()
        let api = try XCTUnwrap(NativeReminderAPI(port: 8000, http: http))
        let service = ActionService(target: ReminderTarget(store: store), book: ReceiptBook(url: nil), api: api)
        store.accessNow = .denied
        _ = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(store.createCalls, 0)
        let report = try body(XCTUnwrap(http.requests.first))
        XCTAssertEqual(report["kind"] as? String, "not_saved")
        XCTAssertEqual(report.count, 5)
        store.accessNow = .allowed
        store.hideOnFetch = true
        var next = offer
        next.proposalID = "next"
        _ = await service.save(offer: next, forwarded: true)
        _ = await service.save(offer: next, forwarded: true)
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertEqual(http.requests.count, 1)
    }

    func testDemoAndUnconfirmedOffersDoNotReportToTheBackend() async throws {
        let http = FakeHTTP(replies: [])
        let store = FakeReminderStore()
        let api = try XCTUnwrap(NativeReminderAPI(port: 8000, http: http))
        let service = ActionService(target: ReminderTarget(store: store), book: ReceiptBook(url: nil), api: api)
        _ = await service.save(offer: offer, forwarded: false)
        XCTAssertEqual(store.createCalls, 0)
        _ = await service.save(offer: .demo(), forwarded: false)
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertTrue(http.requests.isEmpty)
    }

    func testMissingReceiptAckCannotCauseASecondSave() async throws {
        let http = FakeHTTP(replies: [(503, "{}"), (503, "{}"), (200, finished)])
        let api = try XCTUnwrap(NativeReminderAPI(port: 8000, http: http))
        let store = FakeReminderStore()
        let book = ReceiptBook(url: nil)
        let service = ActionService(target: ReminderTarget(store: store), book: book, api: api)
        _ = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(book.all.first?.pendingReport, .finished)
        _ = await service.save(offer: offer, forwarded: true)
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertNil(book.all.first?.pendingReport)
        XCTAssertEqual(http.requests.count, 3)
    }
}
