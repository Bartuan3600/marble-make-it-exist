import XCTest
@testable import PipCore

final class TableLearningTests: XCTestCase {
    // All reads and writes are in memory. The first venue matches the office,
    // then the two addresses diverge.
    private let events = [
        ["M7", "Mill", "Mill", "2028-02-29"],
        ["A2", "Hall", "Loft", "2028-03-04"],
        ["T6", "Yard", "Depot", "2028-10-12"]
    ]
    private let today = DayDate(iso: "2027-01-03")!

    private func sheet(_ name: String, _ headers: [String], _ rows: [[String]] = []) -> TestTable {
        let blank = Array(repeating: "", count: headers.count)
        return TestTable(.init(documentID: "Rehearsal", sheet: "April", table: name, headers: headers,
                               rows: rows.isEmpty ? Array(repeating: blank, count: 3) : rows))
    }

    func testReformatAfterOfferNeedsAnAnswerThenSeparateApprovalAndVerifiedUndo() async throws {
        let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], events)
        let log = sheet("Tour", ["Date", "Ref"])
        let batch = TableBatch(table: log, source: input, key: "Ref")
        _ = await batch.observe()
        log.state.rows[0] = ["2028-02-29", "M7"]
        let original = await batch.observe()
        let old = try XCTUnwrap(original)
        log.state.rows[0][0] = "29.02.2028"
        let manual = log.state
        let question = await batch.observe()
        let ask = try XCTUnwrap(question)
        XCTAssertEqual(ask.question, .dateFormat(destination: "Date", format: .dotted))
        XCTAssertTrue(ask.preview.rows.isEmpty)
        XCTAssertFalse(ask.face.clickAccepts)
        let pending = await batch.pendingReviewID
        XCTAssertNil(pending)
        let visible = await batch.visibleReviewID
        XCTAssertEqual(visible, ask.id)
        for id in [old.id, ask.id] {
            let early = await batch.approve(id)
            XCTAssertNil(early)
        }
        let yes = try XCTUnwrap(Instruction("Yes", for: .table(ask.id)))
        let answer = await batch.respond(to: yes, today: today)
        guard case .review(let review) = answer else { return XCTFail("Yes should prepare a review") }
        XCTAssertNotEqual(review.id, ask.id)
        XCTAssertNil(review.question)
        XCTAssertEqual(review.preview.rows.map(\.values), [["04.03.2028", "A2"], ["12.10.2028", "T6"]])
        let repeated = await batch.respond(to: yes, today: today)
        XCTAssertEqual(repeated, .stale)
        XCTAssertEqual(log.state, manual)
        XCTAssertTrue(log.writes.isEmpty)
        let done = await batch.approve(review.id)
        XCTAssertEqual(done?.preview.verifiedCount, 2)
        XCTAssertEqual(Array(log.state.rows.dropFirst()), review.preview.rows.map(\.values))
        let undo = await batch.undo(review.id)
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(log.state, manual)
    }

    func testOnlyOneRealChoiceAndTheAnswerChangesTheRowsEvenWithColumnsSwapped() async throws {
        for swap in [true, false] {
            for field in ["Office", "Venue"] {
                let order = swap ? [0, 2, 1, 3] : [0, 1, 2, 3]
                let headers = order.map { ["Ref", "Office", "Venue", "Day"][$0] }
                let input = sheet("Shows", headers, events.map { row in order.map { row[$0] } })
                let log = sheet("Dispatch", ["Location", "Ref"])
                let batch = TableBatch(table: log, source: input, key: "Ref")
                _ = await batch.observe()
                log.state.rows[0] = ["Mill", "M7"]
                let question = await batch.observe()
                let ask = try XCTUnwrap(question)
                XCTAssertEqual(ask.question, .source(destination: "Location", first: headers[1], second: headers[2]))
                XCTAssertTrue(ask.preview.rows.isEmpty)
                for phrase in ["yes", "yes but maybe", "use either", "Office or Venue", "only the first two"] {
                    let note = try XCTUnwrap(Instruction(phrase, for: .table(ask.id)))
                    let result = await batch.respond(to: note, today: today)
                    XCTAssertEqual(result, .unavailable)
                }
                let note = try XCTUnwrap(Instruction(field.lowercased(), for: .table(ask.id)))
                let result = await batch.respond(to: note, today: today)
                guard case .review(let chosen) = result else { return XCTFail() }
                let expected = field == "Venue" ? [["Loft", "A2"], ["Depot", "T6"]] : [["Hall", "A2"], ["Yard", "T6"]]
                XCTAssertEqual(chosen.preview.columns.first?.source, field)
                XCTAssertEqual(chosen.preview.rows.map(\.values), expected)
                let stale = await batch.answer(ask.id, choice: .second)
                XCTAssertNil(stale)
                XCTAssertTrue(log.writes.isEmpty)
                let done = await batch.approve(chosen.id)
                XCTAssertEqual(done?.phase, .done)
                XCTAssertEqual(Array(log.state.rows.dropFirst()), expected)
                let undo = await batch.undo(chosen.id)
                XCTAssertEqual(undo, .removed)
                XCTAssertEqual(log.state.rows[0], ["Mill", "M7"])
            }
        }
    }

    func testNoGuessForThreeChoicesMissingValuesOrUnchangedAlternatives() async {
        for extra in ["third", "empty", "equal", "unsafe"] {
            var rows = events
            if extra == "third" { rows[0][3] = "Mill" }
            if extra == "empty" { rows[1][1] = "" }
            if extra == "unsafe" { rows[2][2] = "=1+2" }
            if extra == "equal" { for i in rows.indices { rows[i][1] = rows[i][2] } }
            let input = sheet("Shows", ["Ref", "Office", "Venue", "Place"], rows)
            let log = sheet("Dispatch", ["Location", "Ref"])
            log.state.rows[0] = ["Mill", "M7"]
            let run = await TableBatch(table: log, source: input, key: "Ref").prepare()
            XCTAssertNil(run, extra)
            XCTAssertTrue(log.writes.isEmpty)
        }
    }

    func testPredictionScoredBeforeLearningFromNextManualRowOnceIncludingFinalRow() async throws {
        let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], events)
        let log = sheet("Tour", ["Date", "Ref"])
        let batch = TableBatch(table: log, source: input, key: "Ref")
        _ = await batch.observe()
        log.state.rows[0] = ["2028-02-29", "M7"]
        _ = await batch.observe()
        log.state.rows[1][1] = "A2"
        _ = await batch.observe()
        log.state.rows[1][0] = "2028-03-04"
        _ = await batch.observe()
        _ = await batch.observe()
        log.state.rows[2] = ["2028-10-13", "T6"]
        _ = await batch.observe()
        let score = await batch.predictions
        XCTAssertEqual(score.matched, 1)
        XCTAssertEqual(score.different, 1)
        XCTAssertTrue(log.writes.isEmpty)
    }

    func testWrongOrderWaitsForAnotherIndependentMatch() async throws {
        let shows = events + [["P3", "Park", "Dock", "2029-01-08"]]
        let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], shows)
        let log = sheet("Tour", ["Date", "Ref"], Array(repeating: ["", ""], count: 4))
        let batch = TableBatch(table: log, source: input, key: "Ref")
        _ = await batch.observe()
        log.state.rows[0] = ["2028-02-29", "M7"]
        let first = await batch.observe()
        XCTAssertEqual(first?.preview.rows.first?.caseID, "A2")
        log.state.rows[1] = ["2028-10-12", "T6"]
        let missed = await batch.observe()
        XCTAssertNil(missed)
        let stale = await batch.approve(try XCTUnwrap(first?.id))
        XCTAssertNil(stale)
        log.state.rows[2] = ["2028-03-04", "A2"]
        let recovered = await batch.observe()
        XCTAssertEqual(recovered?.preview.rows.map(\.values), [["2029-01-08", "P3"]])
        let score = await batch.predictions
        XCTAssertEqual(score.different, 1)
        XCTAssertEqual(score.matched, 1)
        XCTAssertTrue(log.writes.isEmpty)
    }

    func testPredictionsIgnoreInterruptionChangesReplaysAndOwnWrites() async throws {
        for event in ["away", "input", "sheet", "other edit", "stopped", "own", "repeat"] {
            let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], events)
            let log = sheet("Tour", ["Date", "Ref"])
            let batch = TableBatch(table: log, source: input, key: "Ref")
            _ = await batch.observe()
            log.state.rows[0] = ["2028-02-29", "M7"]
            let run = await batch.observe()
            let id = try XCTUnwrap(run?.id)
            switch event {
            case "away": await batch.interruptPrediction()
            case "input": input.state.rows[2][1] = "Other"
            case "sheet":
                log.state = TableState(documentID: "Different", sheet: "April", table: "Tour",
                                       headers: log.state.headers, rows: log.state.rows)
            case "other edit": log.state.rows[0][0] = "2028-02-28"
            case "stopped": await batch.stop(id)
            case "own": _ = await batch.approve(id)
            default:
                log.state.rows[1] = ["2028-03-04", "A2"]
                _ = await batch.observe()
                log.state.rows = Array(repeating: ["", ""], count: 3)
                _ = await batch.observe()
                log.state.rows[0] = ["2028-02-29", "M7"]
                _ = await batch.observe()
            }
            log.state.rows[1] = ["2028-03-04", "A2"]
            _ = await batch.observe()
            let score = await batch.predictions
            XCTAssertEqual(score.matched, event == "repeat" ? 1 : 0, event)
            XCTAssertEqual(score.different, 0, event)
        }
    }

    func testCorrectedFormatCanBeDeclinedAndStaysScopedToTheConfirmedLayout() async throws {
        for use in [true, false] {
            let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], events)
            let log = sheet("Tour", ["Date", "Ref"])
            let batch = TableBatch(table: log, source: input, key: "Ref")
            _ = await batch.observe()
            log.state.rows[0] = ["29.02.2028", "M7"]
            let ask = await batch.observe()
            let decided = await batch.answer(try XCTUnwrap(ask?.id), choice: use ? .first : .second)
            let expected = use ? "04.03.2028" : "2028-03-04"
            XCTAssertEqual(decided?.preview.rows.first?.values.first, expected)
            let renewed = await batch.nextBatch()
            log.state.rows[0] = ["", ""]
            _ = await renewed.observe()
            log.state.rows[0] = ["2028-02-29", "M7"]
            let next = await renewed.observe()
            XCTAssertNil(next?.question)
            XCTAssertEqual(next?.preview.rows.first?.values.first, expected)
            let other = await renewed.nextBatch()
            log.state = TableState(documentID: "Another", sheet: "April", table: "Tour", headers: log.state.headers,
                                   rows: Array(repeating: ["", ""], count: 3))
            _ = await other.observe()
            log.state.rows[0] = ["29.02.2028", "M7"]
            let again = await other.observe()
            XCTAssertNotNil(again?.question)
            XCTAssertTrue(log.writes.isEmpty)
        }
    }

    func testNoFormatGuessForAnInvalidDateChangedDayOrSimultaneousEdit() async {
        for change in ["28.02.2028", "29/02/2028", "29.02.2100", "29.2.2028", "29.02.2028"] {
            let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], events)
            let log = sheet("Tour", ["Date", "Ref"])
            let batch = TableBatch(table: log, source: input, key: "Ref")
            _ = await batch.observe()
            log.state.rows[0] = ["2028-02-29", "M7"]
            _ = await batch.observe()
            log.state.rows[0][0] = change
            if change == "29.02.2028" { log.state.rows[1][1] = "A2" }
            let run = await batch.observe()
            XCTAssertNil(run, change)
            XCTAssertTrue(log.writes.isEmpty)
        }
        XCTAssertNil(TableDateFormat.read("2100-02-29"))
        XCTAssertNil(TableDateFormat.read("31.04.2028"))
        XCTAssertEqual(TableDateFormat.iso.render("29.02.2000"), "2000-02-29")
        let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], events)
        input.state.rows[1][3] = "2028-15-05"
        let log = sheet("Tour", ["Date", "Ref"])
        log.state.rows[0] = ["29.02.2028", "M7"]
        let ask = await TableBatch(table: log, source: input, key: "Ref").prepare()
        XCTAssertNil(ask)
    }

    func testSkipFormatQuestionWhenBothAnswersYieldTheSameRows() async throws {
        let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], events)
        input.state.rows[1][3] = "04.03.2028"
        input.state.rows[2][3] = "12.10.2028"
        let log = sheet("Tour", ["Date", "Ref"])
        log.state.rows[0] = ["29.02.2028", "M7"]
        let offered = await TableBatch(table: log, source: input, key: "Ref").prepare()
        let review = try XCTUnwrap(offered)
        XCTAssertNil(review.question)
        XCTAssertEqual(review.preview.rows.map(\.values), [["04.03.2028", "A2"], ["12.10.2028", "T6"]])
        XCTAssertTrue(log.writes.isEmpty)
    }

    func testAnswerExpiresOnEitherTableChangeDismissalOrStop() async throws {
        for event in ["source", "target", "stop", "dismiss", "permission"] {
            let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], events)
            let log = sheet("Dispatch", ["Location", "Ref"])
            let batch = TableBatch(table: log, source: input, key: "Ref")
            log.state.rows[0] = ["Mill", "M7"]
            let ask = await batch.prepare()
            let id = try XCTUnwrap(ask?.id)
            switch event {
            case "source": input.state.rows[1][1] = "Later edit"
            case "target": log.state.rows[2][1] = "Human entry"
            case "stop": await batch.stop(id)
            case "dismiss": _ = await batch.dismiss(id)
            default: log.isFront = false
            }
            let answered = await batch.answer(id, choice: .first)
            let stale = await batch.approve(id)
            XCTAssertNil(answered, event)
            XCTAssertNil(stale, event)
            XCTAssertTrue(log.writes.isEmpty)
        }
    }

    func testLimitAndSteeringPreserveTheChosenColumnAndTheCorrectedStyle() async throws {
        let rows = zip(events, ["7", "40", "110"]).map { $0 + [$1] }
        let input = sheet("Shows", ["Ref", "Office", "Venue", "Day", "Cost"], rows)
        for date in [true, false] {
            let book = RuleBook(url: nil)
            let log = sheet("Dispatch", [date ? "Date" : "Location", "Ref"])
            let batch = TableBatch(table: log, source: input, key: "Ref", limit: { book.limit })
            log.state.rows[0] = [date ? "29.02.2028" : "Mill", "M7"]
            let ask = await batch.prepare()
            let chosen = await batch.answer(try XCTUnwrap(ask?.id), choice: date ? .first : .second)
            XCTAssertTrue(book.keep(.init(unit: nil, value: 100)))
            let narrow = await batch.applyLimit(try XCTUnwrap(chosen?.id))
            XCTAssertEqual(narrow?.preview.rows.map(\.values), [[date ? "04.03.2028" : "Loft", "A2"]])
            let id = try XCTUnwrap(narrow?.id)
            let edit = try XCTUnwrap(Instruction(date ? "Use tomorrow" : "Why?", for: .table(id)))
            let reply = await batch.respond(to: edit, today: today)
            if date {
                guard case .review(let changed) = reply else { return XCTFail() }
                XCTAssertEqual(changed.preview.rows.first?.values.first, "04.01.2027")
            } else {
                guard case .explanation = reply else { return XCTFail() }
            }
            XCTAssertTrue(log.writes.isEmpty)
        }
    }

    func testChangingBackToTheSourceSpellingOverridesAnAcceptedStyle() async throws {
        let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], events)
        let log = sheet("Tour", ["Date", "Ref"])
        let batch = TableBatch(table: log, source: input, key: "Ref")
        _ = await batch.observe()
        log.state.rows[0] = ["29.02.2028", "M7"]
        let ask = await batch.observe()
        let chosen = await batch.answer(try XCTUnwrap(ask?.id), choice: .first)
        XCTAssertEqual(chosen?.preview.rows.first?.values.first, "04.03.2028")
        log.state.rows[0][0] = "2028-02-29"
        let reverted = await batch.observe()
        XCTAssertEqual(reverted?.preview.rows.first?.values.first, "2028-03-04")
        let old = await batch.approve(try XCTUnwrap(chosen?.id))
        XCTAssertNil(old)
        let fresh = await batch.nextBatch()
        log.state.rows[0][0] = "29.02.2028"
        let again = await fresh.prepare()
        XCTAssertNotNil(again?.question)
        XCTAssertTrue(log.writes.isEmpty)
    }

    func testAnAnsweredChoiceStillStopsOnFirstVerifiedRowAndProtectsLaterUserEdits() async throws {
        let input = sheet("Shows", ["Ref", "Office", "Venue", "Day"], events)
        let log = sheet("Dispatch", ["Location", "Ref"])
        log.state.rows[0] = ["Mill", "M7"]
        let batch = TableBatch(table: log, source: input, key: "Ref")
        let ask = await batch.prepare()
        let chosen = await batch.answer(try XCTUnwrap(ask?.id), choice: .second)
        let id = try XCTUnwrap(chosen?.id)
        let partial = await batch.approve(id) { progress in
            if progress.preview.verifiedCount == 1 { await batch.stop(id) }
        }
        XCTAssertEqual(partial?.phase, .stopped)
        XCTAssertEqual(log.state.rows, [["Mill", "M7"], ["Loft", "A2"], ["", ""]])
        log.state.rows[1][0] = "Hand correction"
        let saved = log.state
        let undo = await batch.undo(id)
        XCTAssertEqual(undo, .refused)
        XCTAssertEqual(log.state, saved)
    }
}
