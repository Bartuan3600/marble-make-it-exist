import XCTest
@testable import PipCore

/// The person's limit ("Leave rows over €1,000 to me") and the saved list of table fills.
final class TableMemoryTests: XCTestCase {
    private let headers = ["Invoice", "Vendor", "Amount"]
    private let docs = [["INV-204", "Alder Studio", "€1,840.00"], ["INV-205", "Fern Press", "€620.00"],
                        ["INV-206", "Ochre Paper", "€2,315.50"], ["INV-207", "Studio Eight", "€948.00"]]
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

    private func source(_ rows: [[String]]? = nil) -> Memory {
        Memory(TableState(documentID: "/tmp/P.numbers", sheet: "S", table: "Invoices", headers: headers, rows: rows ?? docs))
    }
    private func log() -> Memory {
        Memory(TableState(documentID: "/tmp/P.numbers", sheet: "S", table: "Invoice Log", headers: headers,
                          rows: [docs[0]] + Array(repeating: ["", "", ""], count: 4)))
    }

    /// The live demo's made-up past is read by the same books as a real one. A broken file would leave it empty on stage.
    func testTheLiveDemoHistoryLoads() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures/live-demo")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: fixtures, to: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = AppPaths(root: folder)
        XCTAssertEqual(TableRunBook(url: paths.tableRuns).all.map(\.verifiedCount), [3, 2, 2, 4, 4])
        XCTAssertEqual(RoutineBook(url: paths.learnedRoutines).all.map(\.example), ["O-5511", "T-71"])
        XCTAssertEqual(OwnRuleBook(url: paths.ownRules).names, ["Birchwood Legal"])
    }

    func testOnlyOneKindOfSentenceBecomesALimit() {
        for (text, unit, value) in [
            ("Leave invoices over €1,000 to me", "€", 1000.0), ("leave rows over 1000 euros to me.", "€", 1000),
            ("Leave everything above 1.000 € to me", "€", 1000), ("Skip invoices over €1,250.50", "€", 1250.5),
            ("leave all invoices more than $2 500 to me", "$", 2500), ("Leave rows over 300 to me", nil, 300),
            ("leave amounts over a thousand euros to me", "€", 1000), ("Leave amounts over one thousand euros to me", "€", 1000),
            ("Leave any invoices that are over £1,000,000 alone", "£", 1_000_000),
        ] as [(String, String?, Double)] {
            XCTAssertEqual(AmountLimit(phrase: text), AmountLimit(unit: unit, value: value), text)
        }
        for text in ["Leave invoices under €1,000 to me", "Fill invoices over €1,000", "leave invoices to me",
                     "Leave invoices over €0 to me", "Leave invoices over €10 or $20 to me", "skip the last one",
                     "Leave invoices over 1,00,0 to me", "Leave invoices over €1,000 to me and pay the rest", "yes"] {
            XCTAssertNil(AmountLimit(phrase: text), text)
        }
        // The window's blank: only the amount is typed.
        for (text, unit) in [("€1,000", "€"), ("1000", nil), ("1.000 €", "€"), ("1000 euro", "€")] as [(String, String?)] {
            XCTAssertEqual(AmountLimit(phrase: "Leave rows over \(text) to me"), AmountLimit(unit: unit, value: 1000), text)
        }
        for text in ["eee", "0", "-5", "10 or 20"] { XCTAssertNil(AmountLimit(phrase: "Leave rows over \(text) to me"), text) }
        XCTAssertEqual(AmountLimit(unit: "€", value: 1000).sentence, "Leave amounts over €1,000 to me")
        XCTAssertEqual(AmountLimit(phrase: AmountLimit(unit: "€", value: 1000).sentence), AmountLimit(unit: "€", value: 1000))
        XCTAssertEqual(AmountLimit(unit: "€", value: 1250.5).label, "€1,250.50")
    }

    func testSayingTheLimitChangesThisOfferAndTheNextOne() async throws {
        let book = RuleBook(url: nil)
        let target = log()
        let batch = TableBatch(table: target, source: source(), key: "Invoice", limit: { book.limit })
        let prepared = await batch.prepare()
        let offer = try XCTUnwrap(prepared)
        XCTAssertEqual(offer.preview.rows.map(\.caseID), ["INV-205", "INV-206", "INV-207"])
        XCTAssertEqual(offer.preview.columns.map(\.source), headers)
        XCTAssertEqual(offer.preview.sourceTable, "Invoices")

        let note = try XCTUnwrap(Instruction("Yes, but leave invoices over €1,000 to me", for: .table(offer.id)))
        let reply = await batch.respond(to: note, today: day, keep: { book.keep($0) })
        guard case .review(let narrowed) = reply else { return XCTFail("\(reply)") }
        XCTAssertEqual(narrowed.preview.rows.map(\.caseID), ["INV-205", "INV-207"])
        XCTAssertEqual(narrowed.preview.rows.map(\.range), ["A3:C3", "A4:C4"])
        XCTAssertEqual(narrowed.preview.leftOutLine, "INV-206 left for you: over €1,000.")
        XCTAssertEqual(narrowed.face.text, "Same for the other 2?")
        XCTAssertEqual(target.state.rows[1], ["", "", ""], "A rule never writes")

        let stale = await batch.approve(offer.id)
        XCTAssertNil(stale, "The old approval is gone")
        let result = await batch.approve(narrowed.id)
        XCTAssertEqual(result?.phase, .done)
        XCTAssertEqual(target.state.rows.map { $0[0] }, ["INV-204", "INV-205", "INV-207", "", ""])
        let undone = await batch.undo(narrowed.id)
        XCTAssertEqual(undone, .removed)

        // A fresh session asks the same saved rule.
        let fresh = TableBatch(table: log(), source: source(), key: "Invoice", limit: { book.limit })
        let next = await fresh.prepare()
        XCTAssertEqual(next?.preview.rows.map(\.caseID), ["INV-205", "INV-207"])
        XCTAssertTrue(book.forget())
        let again = await TableBatch(table: log(), source: source(), key: "Invoice", limit: { book.limit }).prepare()
        XCTAssertEqual(again?.preview.rows.count, 3)
    }

    func testTheLimitFollowsTheOfferOnScreen() async throws {
        let book = RuleBook(url: nil)
        let batch = TableBatch(table: log(), source: source(), key: "Invoice", limit: { book.limit })
        let prepared = await batch.prepare()
        var run = try XCTUnwrap(prepared)
        let skip = await batch.respond(to: try XCTUnwrap(Instruction("skip the last one", for: .table(run.id))), today: day)
        guard case .review(let shorter) = skip else { return XCTFail() }
        book.keep(AmountLimit(unit: "€", value: 1000))
        var changed = await batch.applyLimit(shorter.id)
        run = try XCTUnwrap(changed)
        XCTAssertEqual(run.preview.rows.map(\.caseID), ["INV-205"])
        // A higher limit brings a row back, but never the one the person skipped.
        book.keep(AmountLimit(unit: "€", value: 5000))
        changed = await batch.applyLimit(run.id)
        run = try XCTUnwrap(changed)
        XCTAssertEqual(run.preview.rows.map(\.caseID), ["INV-205", "INV-206"])
        XCTAssertNil(run.preview.leftOutLine)
        // Nothing left to offer: the review ends.
        book.keep(AmountLimit(unit: "€", value: 1))
        changed = await batch.applyLimit(run.id)
        XCTAssertNil(changed)
        let pending = await batch.pendingReviewID
        XCTAssertNil(pending)
    }

    func testAnAmountThatCannotBeComparedIsLeftToThePerson() async throws {
        let rows = [docs[0], ["INV-205", "Fern Press", "$620.00"], ["INV-206", "Ochre Paper", "open"],
                    ["INV-207", "Studio Eight", "€948.00"]]
        let batch = TableBatch(table: log(), source: source(rows), key: "Invoice",
                               limit: { AmountLimit(unit: "€", value: 1000) })
        let run = await batch.prepare()
        XCTAssertEqual(run?.preview.rows.map(\.caseID), ["INV-207"])
        XCTAssertEqual(run?.preview.leftOutLine, "INV-205, INV-206 left for you: couldn’t compare the amount.")
    }

    func testAFailedSaveKeepsTheOffer() async throws {
        let batch = TableBatch(table: log(), source: source(), key: "Invoice")
        let prepared = await batch.prepare()
        let run = try XCTUnwrap(prepared)
        let reply = await batch.respond(to: try XCTUnwrap(Instruction("Leave rows over €1,000 to me", for: .table(run.id))),
                                        today: day, keep: { _ in false })
        XCTAssertEqual(reply, .unavailable)
        let pending = await batch.pendingReviewID
        XCTAssertEqual(pending, run.id)
    }

    func testRulesAndRunsSurviveARestartAndStayPrivate() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rules = folder.appendingPathComponent("rules.json"), runs = folder.appendingPathComponent("runs.json")

        XCTAssertTrue(RuleBook(url: rules).keep(AmountLimit(unit: "€", value: 1000)))
        XCTAssertEqual(RuleBook(url: rules).limit, AmountLimit(unit: "€", value: 1000))
        XCTAssertTrue(RuleBook(url: rules).forget())
        XCTAssertNil(RuleBook(url: rules).rule)

        let batch = TableBatch(table: log(), source: source(), key: "Invoice")
        let prepared = await batch.prepare()
        let run = try XCTUnwrap(prepared)
        let finished = await batch.approve(run.id)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try TableRunBook(url: runs).put(TableRecord(id: "a", startedAt: start, run: run))
        let book = TableRunBook(url: runs)
        try book.put(TableRecord(id: "a", startedAt: start, run: try XCTUnwrap(finished)))
        let saved = try XCTUnwrap(TableRunBook(url: runs).all.first)
        XCTAssertEqual(TableRunBook(url: runs).all.count, 1)
        XCTAssertEqual(saved.outcome, .done)
        XCTAssertEqual(saved.verifiedCount, 3)
        XCTAssertEqual(saved.table, "Invoice Log")
        XCTAssertEqual(saved.document, "/tmp/P.numbers")
        let mode = try FileManager.default.attributesOfItem(atPath: runs.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        try Data("broken".utf8).write(to: runs)
        XCTAssertTrue(TableRunBook(url: runs).all.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.contains("unreadable") })
    }

    func testOnlyASentenceThatNamesSomethingIsFollowed() {
        for (text, name) in [("Leave Fern Press to me", "Fern Press"), ("leave invoices from fern press to me.", "fern press"),
                             ("Please always skip Ochre Paper", "Ochre Paper"), ("Leave everything from Birch & Co to me", "Birch & Co"),
                             ("Leave INV-205 to me", "INV-205"), ("leave fern press to me", "fern press"), ("Skip “Studio Eight”", "Studio Eight")] {
            XCTAssertEqual(OwnRule.name(in: text), name, text)
        }
        for text in ["eee", "Always write dates as 12 Dec", "skip the last one", "leave big invoices to me", "Skip it", "Leave rows under €5 to me", "Leave A to me",
                     "Leave Fern Press and Ochre Paper to me", "Leave Fern Press to me if it is late", "Leave 2026 to me"] {
            XCTAssertNil(OwnRule.name(in: text), text)
        }
        XCTAssertEqual(OwnRule.match(["fern"], in: ["INV-1", "Fern Press"]), "fern")
        XCTAssertNil(OwnRule.match(["Fern"], in: ["INV-1", "Ferndale"]), "Whole words only")
        XCTAssertEqual(OwnRule.match(["Fern"], in: ["Ferndale Fern"]), "Fern")
    }

    func testOwnRulesNarrowTheOfferAndSurviveARestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("own.json")
        let book = OwnRuleBook(url: file)
        XCTAssertTrue(book.add("Leave  Fern Press to me"))
        XCTAssertTrue(book.add("leave fern press to me"), "The same sentence replaces itself")
        XCTAssertTrue(book.add("Always write dates as 12 Dec"))
        XCTAssertFalse(book.add("  "))
        XCTAssertFalse(book.add(String(repeating: "a", count: 201)))
        XCTAssertEqual(OwnRuleBook(url: file).all.count, 2)
        XCTAssertEqual(OwnRuleBook(url: file).names, ["fern press"], "Case does not matter; the other sentence is a note")
        XCTAssertTrue(book.add("Leave Fern Press to me"))
        let saved = OwnRuleBook(url: file)
        XCTAssertEqual(saved.names, ["Fern Press"], "The newer spelling replaced it")

        let target = log()
        let batch = TableBatch(table: target, source: source(), key: "Invoice",
                               limit: { AmountLimit(unit: "€", value: 1000) }, names: { saved.names })
        let offer = await batch.prepare()
        XCTAssertEqual(offer?.preview.rows.map(\.caseID), ["INV-207"])
        XCTAssertEqual(offer?.preview.leftOutLine, "INV-205 left for you: Fern Press. INV-206 left for you: over €1,000.")
        // Forgetting the rule while the offer is up brings the row back, with a new id.
        XCTAssertTrue(saved.forget(try XCTUnwrap(saved.all.first { $0.name != nil }).id))
        let wider = await batch.applyLimit(try XCTUnwrap(offer).id)
        XCTAssertEqual(wider?.preview.rows.map(\.caseID), ["INV-205", "INV-207"])
        XCTAssertNotEqual(wider?.id, offer?.id)
        XCTAssertEqual(target.state.rows[1], ["", "", ""], "A rule never writes")
    }

    func testAnApprovedFillTeachesOneRoutineThatCanBeSwitchedOffAndForgotten() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("learned.json")
        let book = RoutineBook(url: file)
        let batch = TableBatch(table: log(), source: source(), key: "Invoice")
        let prepared = await batch.prepare()
        let offer = try XCTUnwrap(prepared)

        XCTAssertFalse(book.learn(offer), "An offer alone teaches nothing")
        XCTAssertFalse(book.isOff(offer), "Unknown tables are never off")
        let approved = await batch.approve(offer.id)
        let done = try XCTUnwrap(approved)
        XCTAssertTrue(book.learn(done))
        let routine = try XCTUnwrap(book.all.first)
        XCTAssertEqual(routine.title, "Invoices → Invoice Log")
        XCTAssertEqual(routine.documentName, "P")
        XCTAssertEqual(routine.example, done.example)
        XCTAssertTrue(routine.isOn)

        // Off is kept over a restart, stops the same tables only, and the same tables stay one entry.
        XCTAssertTrue(book.set(routine.id, on: false))
        let reopened = RoutineBook(url: file)
        XCTAssertTrue(reopened.isOff(offer))
        XCTAssertTrue(reopened.learn(done))
        XCTAssertEqual(reopened.all.count, 1)
        XCTAssertTrue(reopened.isOff(offer), "A later run does not switch it on")
        let other = Memory(TableState(documentID: "/tmp/Other.numbers", sheet: "S", table: "Invoice Log", headers: headers,
                                      rows: [docs[0]] + Array(repeating: ["", "", ""], count: 4)))
        let elsewhere = await TableBatch(table: other, source: source(), key: "Invoice").prepare()
        XCTAssertFalse(reopened.isOff(try XCTUnwrap(elsewhere)))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        XCTAssertTrue(reopened.forget(routine.id))
        XCTAssertTrue(RoutineBook(url: file).all.isEmpty)
        XCTAssertFalse(reopened.isOff(offer))
    }

    /// What the watcher does with an offer for tables that are off: end it, and wait for the next typed row.
    func testAnEndedOfferDoesNotComeBackUntilTheNextTypedRow() async throws {
        let target = log(); target.state.rows[0] = ["", "", ""]
        let batch = TableBatch(table: target, source: source(), key: "Invoice")
        _ = await batch.observe()
        target.state.rows[0] = docs[0]
        let first = await batch.observe()
        await batch.stop(try XCTUnwrap(first).id)
        for _ in 0..<3 {
            let again = await batch.observe()
            XCTAssertNil(again)
        }
        target.state.rows[1] = docs[1]
        let next = await batch.observe()
        XCTAssertEqual(next?.preview.rows.map(\.caseID), ["INV-206", "INV-207"])
    }

    func testAnswersToALessonUseTheBrainsOwnContract() async throws {
        let http = FakeHTTP(replies: [(200, "{}"), (409, "{}")])
        let api = LocalAPI(port: 8123, http: http)
        let kept = await api.answer(learned: "learn-1", keep: true)
        let refused = await api.answer(learned: "learn-1", keep: false)
        XCTAssertTrue(kept)
        XCTAssertFalse(refused)
        let kinds = try http.requests.map { request -> String? in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/outcome")
            let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(body["learned_id"], "learn-1")
            XCTAssertFalse(body["session_id"]?.isEmpty ?? true)
            XCTAssertFalse(body["case_id"]?.isEmpty ?? true)
            return body["kind"]
        }
        XCTAssertEqual(kinds, ["confirm_learning", "undo_learning"])
    }
}
