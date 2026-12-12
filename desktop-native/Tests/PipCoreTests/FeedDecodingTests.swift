import XCTest
@testable import PipCore

final class FeedDecodingTests: XCTestCase {
    func testEmptyFeed() throws {
        let s = Samples.snapshot(Samples.empty)
        XCTAssertEqual(s.session, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(s.revision, 0)
        XCTAssertFalse(s.closed)
        XCTAssertNil(s.current)
        XCTAssertTrue(s.parked.isEmpty)
    }

    func testCurrentOfferFromThePythonTestPayload() throws {
        let s = Samples.snapshot(Samples.current)
        let offer = try XCTUnwrap(s.current)
        XCTAssertEqual(offer.offerID, "offer-999cfe87710f")
        XCTAssertEqual(offer.revision, 1)
        XCTAssertEqual(offer.binding, "11111111-2222-3333-4444-555555555555/INV-204")
        XCTAssertEqual(offer.expiresInS, 1795.8)
        let p = offer.proposal
        XCTAssertEqual(p.proposalID, "prop-1")
        XCTAssertEqual(p.caseID, "INV-204")
        XCTAssertEqual(p.decision, "offer")
        XCTAssertEqual(p.routineName, "Invoice follow-up")
        XCTAssertEqual(p.pillText, "Follow up Mon 14 Dec? ⌥↑")
        XCTAssertEqual(p.sourceSummary, "From 2 past runs")
        XCTAssertFalse(p.requiresSendConfirmation)
        XCTAssertEqual(p.ghostFields, [GhostField(fieldID: "followup-date", label: "Follow-up", value: "2026-12-14")])
        XCTAssertEqual(p.followUpDate, DayDate(iso: "2026-12-14"))
    }

    func testPillOfferStripsTheBrainsKeyHintAndKeepsTheDay() throws {
        let offer = Samples.offer
        XCTAssertEqual(offer.line, "Follow up Mon 14 Dec?")
        XCTAssertEqual(offer.due.iso, "2026-12-14")
        XCTAssertEqual(offer.due.label, "Mon 14 Dec")
        XCTAssertEqual(offer.proposalID, "prop-1")
        XCTAssertEqual(offer.realCaseID, "INV-204")
        XCTAssertFalse(offer.isQuestion)
        XCTAssertFalse(offer.isDemo)
    }

    func testDraftOfferHasNoFollowUpDaySoThePillCannotActOnIt() throws {
        let s = Samples.snapshot(Samples.draftCurrentAndParked)
        let offer = try XCTUnwrap(s.current)
        XCTAssertTrue(offer.proposal.requiresSendConfirmation)
        XCTAssertNil(offer.proposal.followUpDate)
        XCTAssertNil(PillOffer(feed: offer), "a reminder draft is not a Reminder: no pill, nothing invented")
        XCTAssertEqual(s.parked, [ParkedOffer(offerID: "offer-999cfe87710f", revision: 1, caseID: "INV-204",
                                              routineName: "Invoice follow-up",
                                              pillText: "Follow up Mon 14 Dec? ⌥↑", ageS: 5.2)])
    }

    func testClosedFeed() {
        XCTAssertTrue(Samples.snapshot(Samples.closed).closed)
    }

    func testBrokenPayloadsThrow() {
        XCTAssertThrowsError(try FeedSnapshot.decode(Data("{}".utf8)))
        XCTAssertThrowsError(try FeedSnapshot.decode(Data("not json".utf8)))
        // An offer without its id cannot be answered, so it is not an offer.
        let noID = #"{"session":"s","revision":1,"current":{"revision":1,"state":{"proposal":{}}}}"#
        XCTAssertThrowsError(try FeedSnapshot.decode(Data(noID.utf8)))
    }

    func testFollowUpDayMustBeAStrictISODay() {
        for bad in ["", "14 Dec", "2026-12-32", "2026-13-01", "2026-2-3", "2026-12-14T00:00", " 2026-12-14", "2026-02-30"] {
            XCTAssertNil(DayDate(iso: bad), bad)
        }
        XCTAssertEqual(DayDate(iso: "2028-02-29")?.label, "Tue 29 Feb")
        XCTAssertEqual(DayDate(iso: "2026-12-11")?.nextWorkday.iso, "2026-12-14")   // Friday -> Monday
        XCTAssertEqual(DayDate(iso: "2026-12-12")?.nextWorkday.iso, "2026-12-14")   // Saturday -> Monday
    }

    func testOnlyOneDefiniteFollowUpIsAnExecutableReminder() {
        let original = Samples.snapshot(Samples.current).current!
        for kind in ["unsure", "repeat_offer", ""] {
            var feed = original
            feed.proposal.kind = kind
            XCTAssertNil(PillOffer(feed: feed))
        }
        var feed = original
        feed.proposal.decision = "ask_mid_run"
        XCTAssertNil(PillOffer(feed: feed))
        feed = original
        feed.proposal.ghostFields += original.proposal.ghostFields
        XCTAssertNil(PillOffer(feed: feed))
        feed = original
        feed.proposal.requiresSendConfirmation = true
        XCTAssertNil(PillOffer(feed: feed))
        feed = original
        feed.proposal.caseID = ""
        XCTAssertNil(PillOffer(feed: feed))
    }

    func testNoApprovalFromMalformedSuccessOrDismissal() {
        for (old, new) in [(#""ok": true"#, #""ok": 1"#), (#""forwarded": true"#, #""forwarded": 1"#),
                           ("accepted", "dismissed"), ("accepted", "unknown"), ("INV-204", "")] {
            let data = Data(Samples.actForwarded.replacingOccurrences(of: old, with: new).utf8)
            if case .accepted = FeedAnswer.from(status: 200, body: data) { XCTFail(old) }
        }
    }

    func testActAnswers() {
        XCTAssertEqual(FeedAnswer.from(status: 200, body: Data(Samples.actForwarded.utf8)), Samples.accepted)
        XCTAssertEqual(FeedAnswer.from(status: 200, body: Data(Samples.actLocalOnly.utf8)), .recorded)
        XCTAssertEqual(FeedAnswer.from(status: 409, body: Data(Samples.actStale.utf8)), .stale)
        XCTAssertEqual(FeedAnswer.from(status: 502, body: Data(Samples.actRejected.utf8)), .unknown("HTTP 502"))
        XCTAssertEqual(FeedAnswer.from(status: 200, body: Data("<html>".utf8)), .unknown("unexpected reply"))
        XCTAssertEqual(FeedAnswer.from(status: 400, body: Data()), .unknown("HTTP 400"))
    }

    func testKeyHintStripping() {
        XCTAssertEqual(PillText.stripKeyHint("Follow up Mon 14 Dec? ⌥↑"), "Follow up Mon 14 Dec?")
        XCTAssertEqual(PillText.stripKeyHint("Route to vendor review? [Tab]"), "Route to vendor review?")
        XCTAssertEqual(PillText.stripKeyHint("Follow up Mon 14 Dec?"), "Follow up Mon 14 Dec?")
        XCTAssertEqual(PillText.oneLine("a\n b   c"), "a b c")
    }

    // MARK: Feed client (fake transport)

    func testPollBuildsTheReadmeURLAndDecodes() async throws {
        let http = FakeHTTP(replies: [(200, Samples.current)])
        let client = FeedClient(port: 8765, http: http)
        let s = try await client.poll(after: 0, wait: 25, session: "abc")
        XCTAssertEqual(s.revision, 1)
        XCTAssertEqual(http.requests[0].url?.absoluteString, "http://127.0.0.1:8765/v1/offer?after=0&wait=25&session=abc")
        XCTAssertEqual(http.requests[0].httpMethod, "GET")
    }

    func testActPostsOfferIDAndItsRevision() async throws {
        let http = FakeHTTP(replies: [(200, Samples.actForwarded), (409, Samples.actStale)])
        let client = FeedClient(port: 8765, http: http)
        let first = await client.act(.accept, offerID: "offer-999cfe87710f", revision: 1)
        XCTAssertEqual(first, Samples.accepted)
        let request = http.requests[0]
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:8765/v1/act")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["action"] as? String, "accept")
        XCTAssertEqual(body["offer_id"] as? String, "offer-999cfe87710f")
        XCTAssertEqual(body["revision"] as? Int, 1)
        XCTAssertEqual(body.count, 3)
        let second = await client.act(.dismiss, offerID: "offer-999cfe87710f", revision: 1)
        XCTAssertEqual(second, .stale)
    }

    func testEveryQuestionToTheHelpersCarriesTheLaunchToken() async throws {
        let http = FakeHTTP(replies: [(200, Samples.current), (200, Samples.actForwarded), (409, "{}"), (200, "[]"),
                                      (200, "[]"), (200, #"{"status":"ok"}"#), (200, "{}"), (200, "{}")])
        let feed = FeedClient(port: 8765, token: "launch", http: http)
        _ = try await feed.poll(after: 0, wait: 25, session: "abc")
        _ = await feed.act(.accept, offerID: "offer-999cfe87710f", revision: 1)
        _ = await feed.steer("Make it Friday", id: "offer-999cfe87710f", revision: 1)
        let api = LocalAPI(port: 8042, token: "launch", http: http)
        _ = try await api.routines()
        _ = try await api.learned()
        _ = await api.healthy()
        _ = await api.modelStatus()
        _ = await api.answer(learned: "x", keep: true)
        XCTAssertEqual(http.requests.count, 8)
        for request in http.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer launch", request.url?.path ?? "")
        }
        XCTAssertEqual(http.requests[7].value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(api.helperAccess, ["url": "http://127.0.0.1:8042", "token": "launch"])
    }

    func testActWithoutAConnectionIsUnknownNotOK() async {
        let client = FeedClient(port: 8765, http: FakeHTTP(replies: []))
        let answer = await client.act(.accept, offerID: "o", revision: 1)
        XCTAssertEqual(answer, .unknown("no connection"))
    }
}

final class FakeHTTP: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [(Int, String)]
    private(set) var requests: [URLRequest] = []

    init(replies: [(Int, String)]) {
        self.replies = replies
    }

    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        try lock.withLock {
            requests.append(request)
            guard !replies.isEmpty else { throw URLError(.cannotConnectToHost) }
            let (status, body) = replies.removeFirst()
            return (status, Data(body.utf8))
        }
    }
}
