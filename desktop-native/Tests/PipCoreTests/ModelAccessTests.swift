import XCTest
@testable import PipCore

/// The switch that lets Eti ask a model: who gets the key, and what an answer may change.
final class ModelAccessTests: XCTestCase {
    private let key = "sk-test-0123456789abcdef"
    private let headers = ["Invoice", "Vendor", "Due"]
    private let docs = [["INV-1", "Alder", "2026-12-18"], ["INV-2", "Birch", "2026-12-18"],
                        ["INV-3", "Cedar", "2026-12-18"], ["INV-4", "Dogwood", "2026-12-18"]]
    private let day = DayDate(iso: "2026-12-14")!

    private final class Memory: TableWriter, @unchecked Sendable {
        var state: TableState
        init(_ state: TableState) { self.state = state }
        func read() throws -> TableState { state }
        func replace(row: Int, expected: TableState, with values: [String]) throws {
            guard state == expected else { throw CocoaError(.fileWriteUnknown) }
            state.rows[row - 2] = values
        }
    }

    private func table(_ name: String, _ rows: [[String]]) -> Memory {
        Memory(TableState(documentID: "/tmp/P.numbers", sheet: "S", table: name, headers: headers, rows: rows))
    }

    private func offer() async throws -> (TableBatch, Memory, TableRun) {
        let log = table("Log", [docs[0]] + Array(repeating: ["", "", ""], count: 4))
        let batch = TableBatch(table: log, source: table("Invoices", docs), key: "Invoice")
        let run = await batch.prepare()
        return (batch, log, try XCTUnwrap(run))
    }

    private func say(_ text: String, _ batch: TableBatch, _ run: TableRun, _ change: TableChange?) async throws -> SteeringReply {
        await batch.respond(to: try XCTUnwrap(Instruction(text, for: .table(run.id))), today: day, interpret: { _, _ in change })
    }

    func testOnlyAUsableKeyTurnsItOnAndItIsNeverPrinted() {
        for bad in [nil, "", "sk-short", "pk-0123456789abcdef0123", "sk-0123456789 abcdef0123", "sk-0123456789\nabcdef0123"] {
            XCTAssertFalse(ModelAccess(key: bad).isOn)
        }
        let on = ModelAccess(key: " \(key)\n")
        XCTAssertEqual(on.serverEnvironment["OPENAI_API_KEY"], key)
        XCTAssertEqual(on.serverEnvironment["PIP_LLM_MODE"], "cloud")
        XCTAssertEqual(on.watcherEnvironment, ["PIP_READ_AHEAD": "1"])
        XCTAssertFalse("\(on)".contains("test"))
        XCTAssertEqual(ModelAccess.rulesOnly.serverEnvironment, ["PIP_LLM_MODE": "mock"])
        XCTAssertTrue(ModelAccess.rulesOnly.watcherEnvironment.isEmpty)
    }

    func testAMaybeOfferCanBeAnsweredButAPlainQuestionCannot() throws {
        let question = Samples.scheduled.replacingOccurrences(of: #""kind": "offer""#, with: #""kind": "question""#)
        let maybe = question.replacingOccurrences(of: #""kind": "question""#, with: #""kind": "question", "model_read": true"#)
        func shown(_ json: String) throws -> PillOffer? {
            let feed = try JSONDecoder().decode(FeedSnapshot.self, from: Data(json.utf8))
            return PillOffer(feed: try XCTUnwrap(feed.current))
        }
        XCTAssertNil(try shown(question))
        XCTAssertEqual(try shown(maybe)?.isQuestion, true)
        XCTAssertEqual(try shown(Samples.scheduled)?.isQuestion, false)
    }

    func testWordsTheRulesDontKnowNarrowTheRowsAndMoveTheDay() async throws {
        let (batch, log, run) = try await offer()
        let reply = try await say("leave out Birch and make it the 20th", batch, run,
                                  TableChange(understood: true, keep: ["INV-3", "INV-4"], date: "2026-12-20"))
        guard case .review(let revised) = reply else { return XCTFail("\(reply)") }
        XCTAssertEqual(revised.preview.rows.map(\.caseID), ["INV-3", "INV-4"])
        XCTAssertEqual(revised.preview.rows.map(\.range), ["A3:C3", "A4:C4"])
        XCTAssertFalse(revised.needsClarification)
        XCTAssertEqual(log.state.rows[1], ["", "", ""], "A model never writes")
        let old = await batch.approve(run.id)
        XCTAssertNil(old, "The old yes no longer counts")
        let done = await batch.approve(revised.id)
        XCTAssertEqual(done?.phase, .done)
        XCTAssertEqual(log.state.rows[1], ["INV-3", "Cedar", "2026-12-20"])
        XCTAssertEqual(log.state.rows[3], ["", "", ""])
        let undone = await batch.undo(revised.id)
        XCTAssertEqual(undone, .removed)
    }

    func testAnAnswerOutsideTheReviewIsAQuestionNotAChange() async throws {
        for change in [TableChange(understood: false, keep: []), TableChange(understood: true, keep: ["INV-9"]),
                       TableChange(understood: true, keep: []), TableChange(understood: true, keep: ["INV-2", "INV-3", "INV-4"]),
                       TableChange(understood: true, keep: ["INV-2"], date: "2026-12-01"),
                       TableChange(understood: true, keep: ["INV-2"], date: "soon")] {
            let (batch, log, run) = try await offer()
            let reply = try await say("leave out the odd one", batch, run, change)
            guard case .review(let same) = reply else { return XCTFail("\(reply)") }
            XCTAssertTrue(same.needsClarification, "\(change)")
            XCTAssertEqual(same.preview.rows.count, 3)
            let saved = await batch.approve(same.id)
            XCTAssertNil(saved)
            XCTAssertEqual(log.state.rows[1], ["", "", ""])
        }
    }

    func testKnownWordsNeverReachAModelAndNoModelMeansTheOldQuestion() async throws {
        let (batch, _, run) = try await offer()
        let note = try XCTUnwrap(Instruction("skip the last one", for: .table(run.id)))
        let reply = await batch.respond(to: note, today: day, interpret: { _, _ in XCTFail("asked"); return nil })
        guard case .review(let shorter) = reply else { return XCTFail("\(reply)") }
        XCTAssertEqual(shorter.preview.rows.count, 2)
        guard case .review(let asked) = try await say("leave out the odd one", batch, shorter, nil) else { return XCTFail() }
        XCTAssertTrue(asked.needsClarification)
    }

    func testAYesDuringTheQuestionWritesNothing() async throws {
        let (batch, log, run) = try await offer()
        let note = try XCTUnwrap(Instruction("leave out Birch", for: .table(run.id)))
        let reply = await batch.respond(to: note, today: day, interpret: { _, _ in
            let early = await batch.approve(run.id)
            XCTAssertNil(early)
            return TableChange(understood: true, keep: ["INV-3", "INV-4"])
        })
        XCTAssertEqual(log.state.rows[1], ["", "", ""])
        guard case .review(let revised) = reply else { return XCTFail("\(reply)") }
        _ = await batch.approve(revised.id)
        XCTAssertEqual(log.state.rows.map { $0[0] }, ["INV-1", "INV-3", "INV-4", "", ""])
    }

    func testTheQuestionGoesToTheLocalApiWithoutAKey() async throws {
        let http = FakeHTTP(replies: [(200, #"{"understood":true,"keep":["INV-2"],"date":null}"#), (503, #"{"error":"no_model"}"#)])
        let api = LocalAPI(port: 8042, http: http)
        let (_, _, run) = try await offer()
        let change = await api.tableChange("only Birch", in: run.preview, today: day)
        XCTAssertEqual(change, TableChange(understood: true, keep: ["INV-2"]))
        let none = await api.tableChange("only Birch", in: run.preview, today: day)
        XCTAssertNil(none)
        XCTAssertEqual(http.requests[0].url?.absoluteString, "http://127.0.0.1:8042/api/v1/assist/table")
        XCTAssertNil(http.requests[0].value(forHTTPHeaderField: "Authorization"))
    }

    func testStatusLineSaysWhatIsTrue() throws {
        func line(_ last: String, _ ms: Int = 432) -> String? {
            ModelStatus(Data(#"{"calls":{"option_choice":{"calls":3,"failed":1,"median_ms":\#(ms)}},"last_outcome":"\#(last)"}"#.utf8))?.line
        }
        XCTAssertEqual(line("ok"), "OpenAI answers in about 0.4 s.")
        XCTAssertEqual(line("http_401"), "OpenAI did not accept this key. Eti uses its rules.")
        XCTAssertEqual(line("timeout"), "OpenAI is not answering right now. Eti uses its rules.")
        XCTAssertNil(ModelStatus(Data("{}".utf8)))
    }
}
