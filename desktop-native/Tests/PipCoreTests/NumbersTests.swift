import XCTest
@testable import PipCore

final class NumbersTests: XCTestCase {
    private let columns = ["Invoice", "Vendor", "Amount", "Due"]
    private let docs = [
        ["AL-1042", "Alder Studio", "€1240.00", "2026-12-18"],
        ["FP-2058", "Fern Press", "€320.00", "2026-12-21"],
        ["OP-3071", "Ochre Paper", "€780.00", "2026-12-23"],
        ["ST-4095", "Studio Eight", "€480.00", "2026-12-28"]
    ]
    private let blank = Array(repeating: "", count: 4)

    private func source(_ rows: [[String]]? = nil) -> TestTable {
        TestTable(TableState(documentID: "/tmp/Intake.numbers", sheet: "Inbox", table: "Source",
                                    headers: columns, rows: rows ?? docs))
    }

    private func session(_ t: TestTable, _ records: TestTable? = nil) -> TableBatch {
        TableBatch(table: t, source: records ?? source(), key: "Invoice")
    }

    private func table(_ order: [Int] = [0, 1, 2, 3]) -> TestTable {
        TestTable(TableState(documentID: "/tmp/December.numbers", sheet: "Ledger", table: "Invoices",
                                    headers: order.map { columns[$0] },
                                    rows: [order.map { docs[0][$0] }, blank, blank, blank]))
    }

    func testMacAdapterRejectsOtherDocumentsAndWritesOnlyToEmptyRows() throws {
        let path = URL(fileURLWithPath: "/tmp/December.numbers").resolvingSymlinksInPath()
        let before = TableState(documentID: path.path, sheet: "Ledger", table: "Invoices",
                                headers: columns, rows: [docs[0], blank])
        let targetRow = docs[1]
        let target = try NumbersDocument(file: path, sheet: "Ledger", table: "Invoices") { data in
            var state = before
            let request = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(request["path"] as? String, path.path)
            if let row = request["row"] as? Int {
                XCTAssertEqual(row, 3)
                XCTAssertEqual(request["values"] as? [String], targetRow)
                state.rows[1] = targetRow
            }
            return try JSONEncoder().encode(state)
        }
        XCTAssertEqual(try target.read(), before)
        XCTAssertThrowsError(try target.replace(row: 1, expected: before, with: targetRow))
        XCTAssertThrowsError(try target.replace(row: 2, expected: before, with: targetRow))
        XCTAssertThrowsError(try target.replace(row: 3, expected: before, with: ["=bad", "1", "2", "3"]))
        try target.replace(row: 3, expected: before, with: targetRow)
        let other = try NumbersDocument(file: path, sheet: "Other", table: "Invoices") { _ in
            try JSONEncoder().encode(before)
        }
        XCTAssertThrowsError(try other.read())
        let unchanged = try NumbersDocument(file: path, sheet: "Ledger", table: "Invoices") { _ in
            try JSONEncoder().encode(before)
        }
        XCTAssertThrowsError(try unchanged.replace(row: 3, expected: before, with: targetRow))
    }

    func testNumbersMakesOneCheckedRequestPerRowAndCanStillStopBetweenRows() async throws {
        let t = table()
        let initial = t.state
        let path = URL(fileURLWithPath: initial.documentID)
        let records = TableState(documentID: path.path, sheet: initial.sheet, table: "Inbox",
                                 headers: columns, rows: docs)
        let inbox = try NumbersDocument(file: path, sheet: initial.sheet, table: records.table) { _ in
            t.calls.append("source")
            return try JSONEncoder().encode(records)
        }
        let log = try NumbersDocument(file: path, sheet: initial.sheet, table: initial.table) { data in
            struct Request: Decodable {
                let expected, source: TableState?
                let row: Int?
                let values: [String]?
            }
            let request = try JSONDecoder().decode(Request.self, from: data)
            if let row = request.row, let values = request.values {
                let clearing = values.allSatisfy(\.isEmpty)
                XCTAssertEqual(request.source, clearing ? nil : records)
                t.calls.append(clearing ? "undo" : "write")
                try t.replace(row: row, expected: XCTUnwrap(request.expected), with: values)
            } else { t.calls.append("destination") }
            return try JSONEncoder().encode(t.state)
        }
        let batch = TableBatch(table: log, source: inbox, key: "Invoice")
        let pending = await batch.prepare()
        let run = try XCTUnwrap(pending)
        t.calls = []
        let result = await batch.approve(run.id) { progress in
            if progress.preview.verifiedCount == 2 { await batch.stop(run.id) }
        }
        XCTAssertEqual(result?.phase, .stopped)
        XCTAssertEqual(result?.preview.verifiedCount, 2)
        XCTAssertEqual(t.calls, ["write", "write"])
        let undo = await batch.undo(run.id)
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(t.calls, ["write", "write", "destination", "undo", "undo"])
        XCTAssertEqual(t.state, initial)
    }

    func testNumericExamplesRequireExactAmountAndCurrency() {
        for (text, display, value) in [
            ("€9,510.25", "9.510,25\u{a0}€", 9510.25),
            ("$74.00", "$74", 74.0), ("£3400", "£3\u{202f}400.00", 3400.0),
            ("0", "0,00", 0.0), ("5123.4", "5,123.40", 5123.4)
        ] {
            XCTAssertTrue(CellAmount.matches(text, nil, display, value))
            XCTAssertTrue(CellAmount.matches(display, value, text, nil))
            XCTAssertFalse(CellAmount.matches(text, nil, display, value + 0.001))
            XCTAssertFalse(CellAmount.matches(text, nil, display, nil))
        }
        for bad in ["$74.00", "74.00", "€074.00", "€74,000", "€7 4.00", "€74.01", "=74"] {
            XCTAssertFalse(CellAmount.matches(bad, nil, "74,00 €", 74), bad)
        }
        XCTAssertFalse(CellAmount.matches("007", nil, "7", 7))
        XCTAssertFalse(CellAmount.matchesExample("001", nil, "1", nil))
        XCTAssertFalse(CellAmount.matchesExample("1,23", nil, "1.23", nil))
        XCTAssertTrue(CellAmount.matchesExample("£2,315.50", nil, "2 315,50 £", nil))
        XCTAssertFalse(CellAmount.matches("£2,315.50", nil, "2 315,50 £", nil))
    }

    func testPayablesExampleInEitherLocaleWithTextOrCurrencyCells() async throws {
        let rows = [["INV-204", "Alder Studio", "€1,840.00"], ["INV-205", "Fern Press", "€620.00"],
                    ["INV-206", "Ochre Paper", "€2,315.50"], ["INV-207", "Studio Eight", "€948.00"]]
        let headers = ["Invoice ID", "Vendor", "Total"]
        let data = TestTable(TableState(documentID: "Payables", sheet: "Payables", table: "Invoices",
                                        headers: headers, rows: rows))
        for (display, raw, expected) in [
            ("€1,840.00", nil, true), ("1.840,00\u{a0}€", 1840.0, true), ("1.840,00 €", nil, true),
            ("1.840,00 €", 1840.001, false), ("1.840,01 €", nil, false), ("1.840,00 $", nil, false),
            ("1.840,00", nil, false), ("€1,840", nil, false),
            ("1840", nil, true), ("1840", 1840.0, true), ("1.840,00", 1840.0, true),
            ("1840", 1840.001, false), ("01840", nil, false), ("1841", 1841.0, false)
        ] {
            let empty = Array(repeating: ["", "", ""], count: 4)
            let log = TestTable(TableState(documentID: "Payables", sheet: "Payables", table: "Invoice Log",
                                           headers: headers, rows: empty))
            let batch = TableBatch(table: log, source: data, key: headers[0])
            _ = await batch.observe()
            log.state.rows[0] = ["INV-204", "Alder Studio", ""]
            let partial = await batch.observe()
            XCTAssertNil(partial)
            log.state.rows[0][2] = display
            if let raw { log.state.numbers = [0: [nil, nil, raw]] }
            let manual = log.state
            let known = TableBatch(table: log, source: data, key: headers[0],
                                   mapping: headers.map { .init(source: $0, destination: $0) })
            let knownOffer = await known.observe()
            XCTAssertEqual(knownOffer?.preview.rows.map(\.values), Array(rows.dropFirst()), display)
            XCTAssertEqual(knownOffer?.preview.leftOut.isEmpty, expected, display)
            let offer = await batch.observe()
            XCTAssertEqual(offer != nil, expected, display)
            XCTAssertTrue(log.writes.isEmpty)
            guard let offer, expected else { continue }
            XCTAssertEqual(offer.preview.rows.map(\.values), Array(rows.dropFirst()))
            let saved = await batch.approve(offer.id)
            XCTAssertEqual(saved?.preview.verifiedCount, 3)
            let undo = await batch.undo(offer.id)
            XCTAssertEqual(undo, .removed)
            XCTAssertEqual(log.state, manual)
            XCTAssertEqual(data.state.rows, rows)
        }
    }

    func testSpokenApprovalIsBoundToAnUndoableTableAndTheCurrentReview() async throws {
        let day = try XCTUnwrap(DayDate(iso: "2026-12-14"))
        let t = table()
        t.allowsVoiceApproval = false
        let batch = session(t)
        let pending = await batch.prepare()
        let run = try XCTUnwrap(pending)
        let yes = try XCTUnwrap(Instruction("Yes", for: .table(run.id)))
        let reply = await batch.respond(to: yes, today: day)
        XCTAssertEqual(reply, .unavailable)
        XCTAssertTrue(t.writes.isEmpty)
        // A manual approval still uses the normal verified write path.
        let saved = await batch.approve(run.id)
        XCTAssertEqual(saved?.preview.verifiedCount, 3)
        let late = await batch.respond(to: yes, today: day)
        XCTAssertEqual(late, .stale)
    }

    func testSpokenYesChecksBothTablesBeforeBringingNumbersForward() async throws {
        let day = try XCTUnwrap(DayDate(iso: "2026-12-14"))
        for change in ["source", "destination", "background"] {
            let t = table(), records = source()
            let batch = session(t, records)
            let pending = await batch.prepare()
            let run = try XCTUnwrap(pending)
            let yes = try XCTUnwrap(Instruction("Yes", for: .table(run.id)))
            switch change {
            case "source": records.state.rows[2][2] = "€15.00"
            case "destination": t.state.rows[1][0] = "In progress"
            default: t.isFront = false
            }
            let answer = await batch.respond(to: yes, today: day)
            XCTAssertNotEqual(answer, .approve, change)
            XCTAssertTrue(t.writes.isEmpty)
        }
    }

    func testTypedAmountLearnsAndVerifiesOnlyTheReviewedCurrency() async throws {
        for change in ["none", "unit", "edit", "precision"] {
            let t = table()
            t.state.rows[0] = blank
            let batch = session(t)
            _ = await batch.observe()
            t.state.rows[0] = docs[0]
            t.state.rows[0][2] = "1.240,00 €"
            t.state.numbers = [0: [nil, nil, 1240, nil]]
            let manual = t.state
            let offer = await batch.observe()
            let run = try XCTUnwrap(offer)
            XCTAssertEqual(run.preview.rows.map(\.values), Array(docs.dropFirst()))
            let yes = try XCTUnwrap(Instruction("Yes", for: .table(run.id)))
            let approval = await batch.respond(to: yes, today: try XCTUnwrap(DayDate(iso: "2026-12-14")))
            XCTAssertEqual(approval, .approve)
            XCTAssertTrue(t.writes.isEmpty)
            t.localize = change == "unit" ? "$" : "€"
            let result = await batch.approve(run.id)
            if change == "unit" {
                XCTAssertEqual(result?.phase, .failed(1))
                XCTAssertEqual(result?.preview.verifiedCount, 0)
                continue
            }
            XCTAssertEqual(result?.preview.verifiedCount, 3)
            if change == "edit" { t.state.rows[1][2] = "€320.00" }
            if change == "precision" { t.state.numbers?[1]?[2] = 320.001 }
            let beforeUndo = t.state
            let undo = await batch.undo(run.id)
            XCTAssertEqual(undo, change == "none" ? .removed : .refused)
            XCTAssertEqual(t.state, change == "none" ? manual : beforeUndo)
        }
    }

    func testAdapterRejectsHiddenPrecisionAndMalformedNumberRows() throws {
        let path = URL(fileURLWithPath: "/tmp/Trial.numbers")
        for raw in [[0: [nil, nil, 1240.001, nil]], [0: [nil, nil, 1240]], [1: [nil, nil, 1240, nil]]] as [[Int: [Double?]]] {
            var state = TableState(documentID: path.path, sheet: "S", table: "T", headers: columns, rows: [docs[0]])
            state.numbers = raw
            let bytes = try JSONEncoder().encode(state)
            let reader = try NumbersDocument(file: path, sheet: "S", table: "T") { _ in bytes }
            XCTAssertThrowsError(try reader.read())
        }
    }

    func testAdvisoryNeverMakesAReminderOrClaimsUserRuns() throws {
        let json = """
        {"proposal_id":"p","case_id":"O-3","decision":"offer","kind":"repeat_offer",
         "workflow_id":"log-new-orders","action_type":"none","learned_from":[],
         "repeat_targets":[{"case_id":"O-4","label":"O-4"}],"remaining_count":1}
        """
        let proposal = try JSONDecoder().decode(Proposal.self, from: Data(json.utf8))
        XCTAssertEqual(proposal.remainingCount, 1)
        XCTAssertEqual(proposal.repeatTargets.first?.caseID, "O-4")
        XCTAssertNil(proposal.verifiedRunCount)
        XCTAssertNil(PillOffer(feed: FeedOffer(offerID: "fresh", revision: 1, proposal: proposal)))
        for broken in [json.replacingOccurrences(of: ":1}", with: ":2}"),
                       json.replacingOccurrences(of: "none", with: "schedule_followup")] {
            XCTAssertThrowsError(try JSONDecoder().decode(Proposal.self, from: Data(broken.utf8)))
        }
    }

    func testReminderTracksRealReviewAndLosesAuthorityOnChange() async throws {
        var reminder = ReviewReminder<TableRun.ID>()
        reminder.isEnabled = true
        let now = ContinuousClock.now
        for action in ["approve", "dismiss", "stop", "edit"] {
            let t = table()
            let batch = session(t)
            let pending = await batch.prepare()
            let id = try XCTUnwrap(pending?.id)
            let waiting = await batch.pendingReviewID
            XCTAssertEqual(waiting, id)
            _ = reminder.update(waitingFor: waiting, away: true, now: now)
            let visible = reminder.update(waitingFor: waiting, away: true, now: now + .seconds(45))
            XCTAssertNotNil(visible)
            XCTAssertTrue(t.writes.isEmpty)
            switch action {
            case "approve": await batch.approve(id)
            case "dismiss": _ = await batch.dismiss(id)
            case "stop": await batch.stop()
            default:
                t.state.rows[1][2] = "In progress"
                _ = await batch.observe()
            }
            let after = await batch.pendingReviewID
            XCTAssertNil(after)
            XCTAssertNil(reminder.update(waitingFor: after, away: true, now: now + .seconds(46)))
            XCTAssertNil(reminder.visible)
            if action != "approve" { XCTAssertTrue(t.writes.isEmpty) }
        }
    }

    func testOnlyFirstTwoShowsExactRevisedItemsAndRequiresNewApproval() async throws {
        let output = table()
        let batch = session(output)
        let date = try XCTUnwrap(DayDate(iso: "2026-12-14"))
        let review = await batch.prepare()
        let first = try XCTUnwrap(review)
        let note = try XCTUnwrap(Instruction("Only the first two and make it Tuesday", for: .table(first.id)))
        let reply = await batch.respond(to: note, today: date)
        guard case .review(let changed) = reply else { return XCTFail("Missing revision") }
        let card = try XCTUnwrap(changed.face.routine)
        XCTAssertFalse(changed.needsClarification)
        XCTAssertEqual(card.items.map(\.label), ["FP-2058", "OP-3071"])
        XCTAssertEqual(card.items.map(\.id), changed.preview.rows.map(\.id))
        XCTAssertTrue(card.items[0].detail.contains("A3:D3"))
        XCTAssertTrue(card.items[0].detail.contains("2026-12-15"))
        XCTAssertEqual(card.remainingCount, 2)
        XCTAssertEqual(card.verifiedCount, 0)
        XCTAssertTrue(card.items.allSatisfy { $0.state == .pending })
        let old = await batch.approve(first.id)
        XCTAssertNil(old)
        XCTAssertTrue(output.writes.isEmpty)
        let saved = await batch.approve(changed.id)
        XCTAssertEqual(saved?.face.routine?.verifiedCount, 2)
        XCTAssertEqual(saved?.face.routine?.remainingCount, 0)
        XCTAssertEqual(output.writes, [3, 4])
    }

    func testSkipLastAndUseWednesdayRequiresNewAcceptance() async throws {
        let t = table()
        let batch = session(t)
        let monday = try XCTUnwrap(DayDate(iso: "2026-12-14"))
        let pending = await batch.prepare()
        let old = try XCTUnwrap(pending)
        let note = try XCTUnwrap(Instruction("Yes, but skip the last one and use Wednesday.", for: .table(old.id)))
        let answer = await batch.respond(to: note, today: monday)
        guard case .review(let changed) = answer else { return XCTFail("Expected revised preview") }
        XCTAssertFalse(changed.needsClarification)
        XCTAssertNotEqual(old.id, changed.id)
        XCTAssertEqual(changed.preview.rows.map(\.values), [
            ["FP-2058", "Fern Press", "€320.00", "2026-12-16"],
            ["OP-3071", "Ochre Paper", "€780.00", "2026-12-16"]
        ])
        let oldApproval = await batch.approve(old.id)
        let late = await batch.respond(to: try XCTUnwrap(Instruction("Yes", for: .table(old.id))), today: monday)
        let fresh = await batch.respond(to: try XCTUnwrap(Instruction("Yes", for: .table(changed.id))), today: monday)
        XCTAssertEqual(late, .stale)
        XCTAssertEqual(fresh, .approve)
        let replay = await batch.respond(to: note, today: monday)
        XCTAssertNil(oldApproval)
        XCTAssertEqual(replay, .stale)
        XCTAssertTrue(t.writes.isEmpty)
        let saved = await batch.approve(changed.id)
        XCTAssertEqual(saved?.phase, .done)
        XCTAssertEqual(t.writes, [3, 4])
        XCTAssertEqual(t.state.rows[3], blank)
        XCTAssertEqual(t.state.rows[2][3], "2026-12-16")
        let undone = await batch.undo(changed.id)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(t.state.rows, [docs[0], blank, blank, blank])
    }

    func testAdviceIsBoundToCurrentRowsAndNeverSaves() async throws {
        let t = table()
        let batch = session(t)
        let day = try XCTUnwrap(DayDate(iso: "2026-12-14"))
        let pending = await batch.prepare()
        var review = try XCTUnwrap(pending)
        for text in ["Why?", "Yes", "Approve", "Save it"] {
            let note = try XCTUnwrap(Instruction(text, for: .table(review.id)))
            let answer = await batch.respond(to: note, today: day)
            if text == "Why?" {
                guard case .explanation(let why) = answer else { return XCTFail() }
                XCTAssertFalse(why.isEmpty)
            } else if text == "Save it" {
                XCTAssertEqual(note.intent, .save)
                XCTAssertEqual(answer, .unavailable, "Saving a routine must never approve spreadsheet writes")
            } else {
                XCTAssertEqual(answer, .approve)
            }
        }
        for text in ["Do not skip the last one", "Use Monday", "Wednesday or Thursday", "Set total to 3",
                     "Only the first zero", "Only the first 4", "Only the first 2 and skip last", "Only 2?"] {
            let note = try XCTUnwrap(Instruction(text, for: .table(review.id)))
            let result = await batch.respond(to: note, today: day)
            guard case .review(let blocked) = result else { return XCTFail(text) }
            XCTAssertTrue(blocked.needsClarification)
            XCTAssertFalse(blocked.face.clickAccepts)
            let previous = await batch.approve(review.id)
            let current = await batch.approve(blocked.id)
            XCTAssertNil(previous)
            XCTAssertNil(current)
            review = blocked
        }
        let edit = try XCTUnwrap(Instruction("Use tomorrow’s date", for: .table(review.id)))
        guard case .review(let clear) = await batch.respond(to: edit, today: day) else { return XCTFail() }
        XCTAssertFalse(clear.needsClarification)
        XCTAssertEqual(clear.preview.rows[0].values[3], "2026-12-15")
        let stop = try XCTUnwrap(Instruction("Stop", for: .table(clear.id)))
        let stopped = await batch.respond(to: stop, today: day)
        XCTAssertEqual(stopped, .stopped)
        let denied = await batch.approve(clear.id)
        XCTAssertNil(denied)
        XCTAssertTrue(t.writes.isEmpty)
    }

    func testDateCorrectionNeedsOneDateFieldAndUnchangedTables() async throws {
        let today = try XCTUnwrap(DayDate(iso: "2026-12-14"))
        for headings in [["Ref", "Received", "Status"], ["Ref", "Due", "Date"]] {
            let records = [["A", "2026-12-16", "2026-12-18"], ["B", "2026-12-17", "2026-12-23"]]
            let input = TestTable(TableState(documentID: "One", sheet: "A", table: "B", headers: headings, rows: records))
            let t = TestTable(TableState(documentID: "One", sheet: "A", table: "C", headers: headings, rows: [records[0], ["", "", ""]]))
            let batch = TableBatch(table: t, source: input, key: "Ref")
            let first = await batch.prepare()
            let note = try XCTUnwrap(Instruction("Use Wednesday", for: .table(try XCTUnwrap(first?.id))))
            guard case .review(let held) = await batch.respond(to: note, today: today) else { return XCTFail() }
            XCTAssertTrue(held.needsClarification)
            t.state.rows[1][0] = "Human edit"
            let again = try XCTUnwrap(Instruction("Skip the last one", for: .table(held.id)))
            let result = await batch.respond(to: again, today: today)
            XCTAssertEqual(result, .stale)
            XCTAssertTrue(t.writes.isEmpty)
        }
    }

    func testEveryColumnOrderAndRoundTrip() async throws {
        var count = 0
        for a in 0..<4 {
            for b in 0..<4 where a != b {
                for c in 0..<4 where c != a && c != b {
                    let order = [a, b, c, 6 - a - b - c]
                    let t = table(order)
                    let start = t.state
                    let batch = session(t)
                    let offer = await batch.prepare()
                    let run = try XCTUnwrap(offer)
                    XCTAssertEqual(t.writes, [])
                    XCTAssertEqual(run.preview.rows.map(\.range), ["A3:D3", "A4:D4", "A5:D5"])
                    XCTAssertEqual(run.preview.rows.map(\.values), docs.dropFirst().map { row in order.map { row[$0] } })
                    XCTAssertEqual(run.preview.remainingCount, 3)
                    XCTAssertNil(run.preview.verifiedRunCount)
                    XCTAssertEqual(run.face.text, "Same for the other 3?")
                    let other = await session(table(order)).prepare()
                    let invalid = await batch.approve(try XCTUnwrap(other?.id))
                    XCTAssertNil(invalid)
                    XCTAssertEqual(t.writes, [])
                    let saved = await batch.approve(run.id)
                    XCTAssertEqual(saved?.phase, .done)
                    XCTAssertEqual(saved?.preview.verifiedCount, 3)
                    XCTAssertEqual(t.state.rows, docs.map { row in order.map { row[$0] } })
                    let replay = await batch.approve(run.id)
                    XCTAssertNil(replay)
                    XCTAssertEqual(t.writes, [3, 4, 5])
                    let undo = await batch.undo(run.id)
                    XCTAssertEqual(undo, .removed)
                    XCTAssertEqual(t.state, start)
                    let again = await batch.undo(run.id)
                    XCTAssertEqual(again, .refused)
                    count += 1
                }
            }
        }
        XCTAssertEqual(count, 24)
    }

    func testAmbiguityAndDismissal() async throws {
        for change in 0...6 {
            let t = table()
            var inputs = docs
            switch change {
            case 0: t.state.rows[0] = blank
            case 1: t.state.rows[0].swapAt(0, 1)
            case 2: t.state.rows[3][2] = "Existing value"
            case 3: t.state = TableState(documentID: t.state.documentID, sheet: "Ledger", table: "Invoices",
                                                headers: ["Invoice", "Vendor", "Vendor", "Due"], rows: t.state.rows)
            case 4: inputs[3] = inputs[2]
            case 5: t.state.rows[2] = t.state.rows[0]
            default: t.state.rows[1] = ["only one cell"]
            }
            let run = await session(t, source(inputs)).prepare()
            XCTAssertNil(run)
            XCTAssertEqual(t.writes, [])
        }
        for vendor in ["", "=3+4", " \t=1", "-test", "@unsafe", "one\ntwo"] {
            var rows = docs
            rows[1][1] = vendor
            let bad = await session(table(), source(rows)).prepare()
            XCTAssertNil(bad)
        }
        let t = table()
        let batch = session(t)
        let offer = await batch.prepare()
        let id = try XCTUnwrap(offer?.id)
        _ = await batch.dismiss(id)
        let stale = await batch.approve(id)
        let repeated = await batch.prepare()
        XCTAssertNil(stale)
        XCTAssertNil(repeated)
        XCTAssertTrue(t.writes.isEmpty)
    }

    func testSilentPredictionNeedsEvidenceAndFollowsTheLastSelection() {
        let queue = TestTable(TableState(documentID: "Workshop", sheet: "Queue", table: "Submissions",
            headers: ["Ref", "Author", "Editor"],
            rows: [["A1", "Bea", "Bea"], ["B2", "Jan", "Tao"], ["C3", "Bo", "Dee"],
                   ["D4", "Uli", "Cal"], ["E5", "Freya", "Ali"]]))
        let desk = TestTable(TableState(documentID: "Workshop", sheet: "Desk", table: "Assignments",
            headers: ["Code", "Person"], rows: Array(repeating: ["", ""], count: 5)))
        var study = TableShadow()
        func select(_ row: Int) { study.select(row: row, key: "Ref", source: queue, target: desk) }
        func readBack() -> TableShadow.Outcome { study.readBack(source: queue, target: desk) }

        select(2)
        study.interrupt()  // unrelated app
        XCTAssertEqual(readBack(), .ignored)
        select(2)
        XCTAssertEqual(readBack(), .ignored, "A switch alone teaches nothing")
        select(2)
        desk.state.rows[0] = ["A1", "Bea"]
        XCTAssertEqual(readBack(), .example)
        select(3)
        desk.state.rows[1] = ["B2", "Tao"]
        XCTAssertEqual(readBack(), .example, "The first name matched both columns")
        select(4)
        select(5)  // returned to D4 before entering the next row
        desk.state.rows[2] = ["D4", "Cal"]
        XCTAssertEqual(readBack(), .matched)
        XCTAssertEqual(readBack(), .ignored, "Each change counts only once")
        select(4)
        desk.state.rows[3] = ["C3", "Bo"]
        XCTAssertEqual(readBack(), .different, "Do not learn from the answer before scoring it")
        select(6)
        desk.state.rows[4] = ["E5", "Ali"]
        XCTAssertEqual(readBack(), .example, "A mismatch ends the streak")
        XCTAssertTrue(desk.writes.isEmpty && queue.writes.isEmpty)
    }

    func testSilentPredictionDoesNotCountOldRowsAndScoresARecordMiss() {
        let queue = source()
        let desk = table()  // a pre-existing, perfect first row
        var study = TableShadow()
        study.select(row: 3, key: "Invoice", source: queue, target: desk)
        desk.state.rows[1] = docs[1]
        XCTAssertEqual(study.readBack(source: queue, target: desk), .example)
        study.select(row: 4, key: "Invoice", source: queue, target: desk)
        desk.state.rows[2] = docs[3]
        XCTAssertEqual(study.readBack(source: queue, target: desk), .different)
        XCTAssertTrue(desk.writes.isEmpty)
    }

    func testSilentPredictionDropsUnrelatedOrUnverifiableChanges() {
        for scenario in 0..<8 {
            let input = source()
            let output = table()
            output.state.rows[0] = blank
            var study = TableShadow()
            study.select(row: 2, key: "Invoice", source: input, target: output)
            output.state.rows[0] = docs[0]
            switch scenario {
            case 0: study.interrupt()
            case 1: input.state.rows[1][1] = "Changed"
            case 2: output.state.rows[1] = docs[1]
            case 3: output.state.rows[0] = docs[2]
            case 4: output.state.rows[0][1] = ""
            case 5: output.state.rows[0].removeLast()
            case 6: study = TableShadow()
            default: output.state.rows[0][1] = docs[1][0]
            }
            XCTAssertEqual(study.readBack(source: input, target: output), .ignored, "Scenario \(scenario)")
            XCTAssertTrue(input.writes.isEmpty && output.writes.isEmpty)
        }
    }

    func testPersonalizedOrderFromTheExampleAlone() async throws {
        // Same input, same previously unseen headings. Only the user's first row changes.
        let records = TestTable(TableState(documentID: "/tmp/Triage.numbers", sheet: "QA", table: "Queue",
            headers: ["Request", "Desk", "Owner", "Comment"],
            rows: [["SB-49", "Billing", "Ana", "A"], ["KD-87", "Claims", "Isa", "B"]]))
        for swap in [false, true] {
            let first = swap ? ["Ana", "SB-49", "Billing"] : ["Billing", "SB-49", "Ana"]
            let target = TestTable(TableState(documentID: "/tmp/Out.numbers", sheet: "Work", table: "My list",
                headers: ["Left", "Reference", "Right"], rows: [["Old", "ZX-8", "Item"], ["", "", ""], ["", "", ""], ["", "", ""]]))
            let batch = TableBatch(table: target, source: records, key: "Request")
            let idle = await batch.observe()
            XCTAssertNil(idle)
            target.state.rows[1] = first
            let seen = await batch.observe()
            let proposal = try XCTUnwrap(seen)
            XCTAssertEqual(proposal.preview.rows.map(\.values), [swap ? ["Isa", "KD-87", "Claims"] : ["Claims", "KD-87", "Isa"]])
            XCTAssertEqual(proposal.preview.rows[0].range, "A4:C4")
            XCTAssertEqual(proposal.face.text, "Same for the last one?")
            let secondTick = await batch.observe()
            XCTAssertNil(secondTick)
            XCTAssertTrue(target.writes.isEmpty)
            let saved = await batch.approve(proposal.id)
            XCTAssertEqual(saved?.phase, .done)
            XCTAssertEqual(target.state.rows[2], proposal.preview.rows[0].values)
            XCTAssertEqual(target.state.rows[0][1], "ZX-8")
            XCTAssertEqual(target.state.rows[3], ["", "", ""])
        }
    }

    func testAmbiguityRequiresAnotherExampleAndChangedInputVoidsApproval() async throws {
        let input = source()
        input.state.rows[0][1] = input.state.rows[0][2]
        let t = table()
        t.state.rows[0] = input.state.rows[0]
        let batch = session(t, input)
        let ambiguous = await batch.prepare()
        XCTAssertNil(ambiguous)
        t.state.rows[1] = docs[1]
        let clarified = await batch.observe()
        XCTAssertEqual(clarified?.preview.rows.count, 2)
        input.state.rows[2][1] = "Replacement"
        let outcome = await batch.approve(try XCTUnwrap(clarified?.id))
        XCTAssertEqual(outcome?.phase, .failed(1))
        XCTAssertTrue(t.writes.isEmpty)
    }

    func testUnrelatedChangesCannotStartAReview() async {
        let t = table()
        let batch = session(t)
        let first = await batch.observe()
        XCTAssertNil(first, "Opening an already populated table is not a teaching event")
        t.state.rows[1][1] = docs[1][1]
        let partial = await batch.observe()
        XCTAssertNil(partial)
        t.state.rows[1] = docs[1]
        let complete = await batch.observe()
        XCTAssertEqual(complete?.preview.rows.count, 2)
        t.state.rows[1][1] = "Modified"
        let changed = await batch.observe()
        XCTAssertNil(changed)
        if let id = complete?.id {
            let invalid = await batch.approve(id)
            XCTAssertNil(invalid)
        }
        XCTAssertTrue(t.writes.isEmpty)
    }

    func testNewFormatsFromTwoToNineColumns() async throws {
        // Generate the answer before the demonstration. No invoice labels or money.
        for seed in 0..<120 {
            let width = 2 + seed % 8
            let count = 2 + seed % 11
            let keys = (0..<width).map { "s\(seed)-\($0)" }
            let headings = (0..<width).map { "d\(seed)-\($0)" }
            let order = (0..<width).map { (seed + width - $0) % width }
            let raw = (0..<count).map { row in keys.map { "\($0):\(row)" } }
            let wanted = raw.map { row in order.map { row[$0] } }
            let input = TestTable(TableState(documentID: "/in.numbers", sheet: "A", table: "B",
                headers: keys, rows: raw))
            let blanks = Array(repeating: Array(repeating: "", count: width), count: count)
            let output = TestTable(TableState(documentID: "/out.numbers", sheet: "C", table: "D",
                headers: headings, rows: blanks))
            let batch = TableBatch(table: output, source: input, key: keys[seed % width])
            _ = await batch.observe()
            output.state.rows[0] = wanted[0]
            let original = output.state
            let seen = await batch.observe()
            let preview = try XCTUnwrap(seen)
            XCTAssertTrue(output.writes.isEmpty)
            XCTAssertEqual(preview.preview.rows.map(\.values), Array(wanted.dropFirst()))
            let result = await batch.approve(preview.id)
            XCTAssertEqual(result?.preview.verifiedCount, count - 1)
            XCTAssertEqual(output.state.rows, wanted)
            let undo = await batch.undo(preview.id)
            XCTAssertEqual(undo, .removed)
            XCTAssertEqual(output.state, original)
        }
    }

    func testNewSourceAndSimultaneousChangesStayQuiet() async throws {
        let t = table()
        let input = source()
        let batch = session(t, input)
        _ = await batch.observe()
        input.state.rows[3][2] = "€12.00"
        t.state.rows[1] = docs[1]
        let offer = await batch.observe()
        XCTAssertNil(offer, "No evidence that the manual example belongs to the changed source")
        XCTAssertTrue(t.writes.isEmpty)
    }

    func testLateStopCannotCancelANewerReview() async throws {
        let t = table()
        let batch = session(t)
        let old = await batch.prepare()
        t.state.rows[1] = docs[1]
        let next = await batch.observe()
        let id = try XCTUnwrap(next?.id)
        await batch.stop(try XCTUnwrap(old?.id))
        let stillPending = await batch.pendingReviewID
        XCTAssertEqual(stillPending, id)
        await batch.stop(id)
        let afterStop = await batch.pendingReviewID
        XCTAssertNil(afterStop)
        XCTAssertTrue(t.writes.isEmpty)
    }

    func testStopBeforeWriteAndDoubleApproval() async throws {
        let t = table()
        let batch = session(t)
        let offer = await batch.prepare()
        let id = try XCTUnwrap(offer?.id)
        let result = await batch.approve(id) { _ in
            let second = await batch.approve(id)
            XCTAssertNil(second)
            await batch.stop()
        }
        XCTAssertEqual(result?.phase, .stopped)
        XCTAssertTrue(t.writes.isEmpty)
    }

    func testStalePreviewStopsBeforeWrite() async throws {
        let t = table()
        let batch = session(t)
        let offer = await batch.prepare()
        t.state.rows[2][1] = "Human edit"
        let outcome = await batch.approve(try XCTUnwrap(offer?.id))
        XCTAssertEqual(outcome?.phase, .failed(1))
        XCTAssertTrue(t.writes.isEmpty)
        XCTAssertEqual(t.state.rows[2][1], "Human edit")
    }

    func testInterruptionAfterFirstRowAndUndo() async throws {
        let t = table()
        let batch = session(t)
        let offer = await batch.prepare()
        let id = try XCTUnwrap(offer?.id)
        XCTAssertEqual(offer?.face.canStop, false)
        XCTAssertEqual(offer?.face.numbers?.rows.first?.id, "FP-2058 A3:D3")
        let result = await batch.approve(id) { progress in
            XCTAssertTrue(progress.face.canStop)
            XCTAssertFalse(progress.face.clickAccepts)
            if progress.preview.rows[0].state == .written {
                XCTAssertEqual(progress.preview.verifiedCount, 0)
                await batch.stop(id)
            }
        }
        XCTAssertEqual(result?.phase, .stopped)
        XCTAssertEqual(result?.face.canStop, false)
        XCTAssertEqual(result?.preview.verifiedCount, 1)
        XCTAssertEqual(t.writes, [3])
        t.state.rows[3][2] = "Someone else's entry"
        let undo = await batch.undo(id)
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(t.state.rows[1], blank)
        XCTAssertEqual(t.state.rows[3][2], "Someone else's entry")
        XCTAssertEqual(t.state.rows[0], docs[0])
    }

    func testFailedReadbackAndUserEditsSurvive() async throws {
        let t = table()
        t.corruptAt = 4
        let batch = session(t)
        let offer = await batch.prepare()
        let id = try XCTUnwrap(offer?.id)
        let result = await batch.approve(id)
        XCTAssertEqual(result?.phase, .failed(2))
        XCTAssertEqual(result?.preview.rows.map(\.state), [.verified, .failed, .pending])
        XCTAssertEqual(t.writes, [3, 4])
        t.state.rows[1][1] = "Manual correction"
        let undo = await batch.undo(id)
        XCTAssertEqual(undo, .refused)
        XCTAssertEqual(t.writes, [3, 4])
        XCTAssertEqual(t.state.rows[1][1], "Manual correction")
        XCTAssertEqual(t.state.rows[2][1], "External change")
    }
}

// Access is serialized by TableBatch. Changes between awaited calls simulate user edits.
private final class TestTable: TableWriter, @unchecked Sendable {
    var allowsVoiceApproval = true
    var isFront = true
    var calls: [String] = []
    var state: TableState
    var writes: [Int] = []
    var corruptAt: Int?
    var localize: String?
    init(_ initial: TableState) { state = initial }
    func read() throws -> TableState {
        guard isFront else { throw CocoaError(.fileReadUnknown) }
        return state
    }
    func replace(row: Int, expected: TableState, with values: [String]) throws {
        guard state == expected, row >= 2 else { throw CocoaError(.fileWriteUnknown) }
        state.rows[row - 2] = values
        if let localize {
            if values[2].isEmpty {
                state.numbers?[row - 2] = nil
            } else if let amount = Double(values[2].dropFirst()) {
                state.numbers?[row - 2] = [nil, nil, amount, nil]
                state.rows[row - 2][2] = "\(Int(amount)),00 \(localize)"
            }
        }
        writes.append(row)
        if row == corruptAt { state.rows[row - 2][1] = "External change" }
    }
}
