import XCTest
@testable import PipCore

/// Known work: the columns are given, so Eti offers the rows before the person types an example.
final class KnownMappingTests: XCTestCase {
    private let headers = ["Statement no.", "Artist", "Net"]
    private let mapping = [TablePreview.Column(source: "Statement", destination: "Statement no."),
                           .init(source: "Customer", destination: "Artist"), .init(source: "Commission", destination: "Net")]
    private let docs = [["Nordlicht", "ST-1", "€1,240.00"], ["Fern Press", "ST-2", "€620.00"], ["Ochre", "ST-3", "€948.00"]]
    private let blank = ["", "", ""]
    private let mine = ["ST-0", "Older", "€5.00"]

    private final class Memory: TableWriter, @unchecked Sendable {
        var state: TableState
        var isForm = false
        var writes = 0
        /// Runs after write number n. May change any table.
        var afterWrite: (Int) -> Void = { _ in }
        init(_ state: TableState) { self.state = state }
        var completesRows: Bool { isForm }
        var allowsVoiceApproval: Bool { true }
        func read() throws -> TableState { state }
        func replace(row: Int, expected: TableState, with values: [String]) throws {
            guard state == expected else { throw CocoaError(.fileWriteUnknown) }
            state.rows[row - 2] = values
            state.numbers?[row - 2] = nil
            writes += 1
            afterWrite(writes)
        }
    }

    private func source(_ rows: [[String]]? = nil) -> Memory {
        Memory(TableState(documentID: "/tmp/statements", sheet: "S", table: "Statements",
                          headers: ["Customer", "Statement", "Commission"], rows: rows ?? docs))
    }
    private func log(_ rows: [[String]]) -> Memory {
        Memory(TableState(documentID: "/tmp/L.numbers", sheet: "S", table: "Commission Log", headers: headers, rows: rows))
    }
    private func batch(_ table: Memory, _ source: Memory, _ mapping: [TablePreview.Column]? = nil,
                       names: [String] = [], limit: AmountLimit? = nil, today: @escaping @Sendable () -> String = { "a" }) -> TableBatch {
        TableBatch(table: table, source: source, key: "Statement", mapping: mapping ?? self.mapping,
                   limit: { limit }, names: { names }, today: today)
    }
    private func offered(_ rows: [[String]], _ from: [[String]]? = nil) async -> [String]? {
        await batch(log(rows), source(from)).observe()?.preview.rows.map(\.caseID)
    }

    func testTheFirstLookOffersEveryRowAndUndoEmptiesTheLogAgain() async throws {
        let target = log([blank, blank, blank, blank])
        let batch = batch(target, source())
        let first = await batch.observe()
        let run = try XCTUnwrap(first)
        XCTAssertTrue(run.isKnown)
        XCTAssertEqual(run.example, "")
        XCTAssertEqual(run.preview.columns, mapping)
        XCTAssertEqual(run.preview.rows.map(\.range), ["A2:C2", "A3:C3", "A4:C4"])
        XCTAssertEqual(run.preview.rows[0].values, ["ST-1", "Nordlicht", "€1,240.00"])
        XCTAssertEqual(run.face.text, "Finish these 3?")
        XCTAssertEqual(run.face.why?.reason, "Eti knows this work and fills only what is missing.")
        let again = await batch.observe()
        XCTAssertNil(again, "The same offer is not made twice")
        let pending = await batch.pendingReviewID
        XCTAssertEqual(pending, run.id)
        XCTAssertEqual(target.writes, 0)

        let done = await batch.approve(run.id)
        XCTAssertEqual(done?.phase, .done)
        XCTAssertEqual(target.state.rows.map { $0[0] }, ["ST-1", "ST-2", "ST-3", ""])
        let undone = await batch.undo(run.id)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(target.state.rows, [blank, blank, blank, blank])
        let after = await batch.observe()
        XCTAssertNil(after, "What the person took back is not offered again")
        target.state.rows[0] = mine
        let later = await batch.observe()
        XCTAssertEqual(later?.preview.rows.count, 3)
    }

    func testWithoutAMappingTheTypedRowIsStillNeeded() async {
        let names = ["Statement", "Customer", "Commission"]
        let target = Memory(TableState(documentID: "/tmp/L.numbers", sheet: "S", table: "Log", headers: names,
                                       rows: [["ST-1", "Nordlicht", "€1,240.00"], blank, blank]))
        let batch = TableBatch(table: target, source: source(), key: "Statement", today: { "a" })
        let first = await batch.observe()
        XCTAssertNil(first)
        let asked = await batch.prepare()
        XCTAssertEqual(asked?.isKnown, false)
        XCTAssertEqual(asked?.face.text, "Same for the other 2?")
    }

    func testTheMappingMustFitBothTables() async {
        let twice = [mapping[0], mapping[1], .init(source: "Commission", destination: "Artist")]
        let missing = [mapping[0], mapping[1], .init(source: "Nothing", destination: "Net")]
        let noKey = [TablePreview.Column(source: "Customer", destination: "Statement no."),
                     .init(source: "Commission", destination: "Artist"), .init(source: "Customer", destination: "Net")]
        for bad in [[], Array(mapping.prefix(2)), mapping + [mapping[0]], twice, missing, noKey] {
            let run = await batch(log([blank, blank, blank]), source(), bad).observe()
            XCTAssertNil(run, "\(bad)")
        }
        let reordered = await batch(log([blank, blank, blank]), source(), mapping.reversed()).observe()
        XCTAssertEqual(reordered?.preview.rows[0].values, ["ST-1", "Nordlicht", "€1,240.00"])
        let form = log([blank, blank, blank])
        form.isForm = true
        let onForm = await batch(form, source()).observe()
        XCTAssertNil(onForm)
    }

    func testTheSourceMustBeCleanAndUnique() async {
        for rows in [[], [docs[0], ["Other", "ST-1", "€1.00"]], [docs[0], ["Other", "st-1", "€1.00"]], [docs[0], ["Other", "", "€1.00"]],
                     [docs[0], ["=A1", "ST-9", "€1.00"]], [docs[0], ["", "ST-9", "€1.00"]]] {
            let ids = await offered([blank, blank, blank], rows)
            XCTAssertNil(ids, "\(rows)")
        }
    }

    func testRowsThatAreThereAreSkippedWhereverTheyAre() async throws {
        let second = ["ST-2", "Fern Press", "€620.00"]
        var ids = await offered([mine, second, blank, blank])
        XCTAssertEqual(ids, ["ST-1", "ST-3"])
        let target = log([mine, blank, blank, second, blank])
        let found = await batch(target, source()).observe()
        XCTAssertEqual(found?.preview.rows.map(\.range), ["A3:C3", "A4:C4"])
        ids = await offered([second, ["ST-1", "Nordlicht", "€1,240.00"], ["ST-3", "Ochre", "€948.00"], blank])
        XCTAssertNil(ids, "Nothing is left")
        // Another spelling of the ID, or the ID in another column.
        for row in [["st-2", "Fern Press", "€620.00"], ["Fern Press", "ST-2", "€620.00"]] {
            ids = await offered([mine, row, blank, blank, blank])
            XCTAssertNil(ids, "\(row)")
        }
    }

    func testARowWithOtherValuesIsLeftToThePerson() async throws {
        for wrong in [["ST-2", "Fern Press", "€621.00"], ["ST-2", "Fern", "€620.00"]] {
            let target = log([mine, wrong, blank, blank, blank])
            let batch = batch(target, source())
            let first = await batch.observe()
            let run = try XCTUnwrap(first)
            XCTAssertEqual(run.preview.rows.map(\.caseID), ["ST-1", "ST-3"])
            XCTAssertEqual(run.preview.leftOut, [.init(caseID: "ST-2", unclear: false, differs: true)])
            XCTAssertEqual(run.preview.leftOutLine, "ST-2 differs in the log, left for you.")
            XCTAssertEqual(run.face.why?.source, "ST-2 differs in the log, left for you.")

            let done = await batch.approve(run.id)
            XCTAssertEqual(done?.phase, .done)
            XCTAssertEqual(done?.preview.leftOutLine, "ST-2 differs in the log, left for you.")
            XCTAssertEqual(target.state.rows, [mine, wrong, ["ST-1", "Nordlicht", "€1,240.00"], ["ST-3", "Ochre", "€948.00"], blank])
            let undone = await batch.undo(run.id)
            XCTAssertEqual(undone, .removed)
            XCTAssertEqual(target.state.rows, [mine, wrong, blank, blank, blank], "The person's row is as it was")
        }
    }

    func testConflictsAloneAreNoOfferAndTypingStillStopsIt() async {
        let wrong = docs.map { [$0[1], $0[0], "€1.00"] }
        var ids = await offered(wrong + [blank, blank])
        XCTAssertNil(ids, "Only conflicts are left")
        ids = await offered([wrong[0], ["ST-2", "", ""], blank, blank, blank])
        XCTAssertNil(ids, "The person is still typing")
        // Twice in the log, once right and once wrong: named once, never added again.
        let twice = await batch(log([wrong[0], ["ST-1", "Nordlicht", "€1,240.00"], wrong[0], blank, blank]), source()).observe()
        XCTAssertEqual(twice?.preview.rows.map(\.caseID), ["ST-2", "ST-3"])
        XCTAssertEqual(twice?.preview.leftOut.map(\.caseID), ["ST-1"])
        let two = await batch(log([wrong[0], wrong[1], blank]), source()).observe()
        XCTAssertEqual(two?.preview.leftOutLine, "ST-1, ST-2 differ in the log, left for you.")
        // A pattern learned from a typed row keeps its rule: a row that disagrees means no offer.
        let names = ["Statement", "Customer", "Commission"]
        let typed = Memory(TableState(documentID: "/tmp/L.numbers", sheet: "S", table: "Log", headers: names,
                                      rows: [wrong[0], ["ST-2", "Fern Press", "€620.00"], blank, blank]))
        let learned = await TableBatch(table: typed, source: source(), key: "Statement", today: { "a" }).prepare()
        XCTAssertNil(learned)
    }

    func testAConflictStaysNamedWhenARuleChanges() async throws {
        let book = RuleBook(url: nil)
        let target = log([["ST-2", "Fern Press", "€621.00"], blank, blank])
        let batch = TableBatch(table: target, source: source(), key: "Statement", mapping: mapping, limit: { book.limit })
        let first = await batch.observe()
        book.keep(AmountLimit(unit: "€", value: 1000))
        let limited = await batch.applyLimit(try XCTUnwrap(first).id)
        XCTAssertEqual(limited?.preview.rows.map(\.caseID), ["ST-3"])
        XCTAssertEqual(limited?.preview.leftOutLine, "ST-2 differs in the log, left for you. ST-1 left for you: over €1,000.")
    }

    func testARowTakenOutNeedsANewYes() async throws {
        let target = log([mine, blank, blank, blank])
        let batch = batch(target, source())
        let first = await batch.observe()
        let old = try XCTUnwrap(first)
        let unknown = await batch.leaveOut("ST-9", from: old.id)
        XCTAssertNil(unknown)
        let second = await batch.leaveOut("ST-2", from: old.id)
        let run = try XCTUnwrap(second)
        XCTAssertNotEqual(run.id, old.id)
        XCTAssertEqual(run.preview.rows.map(\.caseID), ["ST-1", "ST-3"])
        XCTAssertEqual(run.preview.rows.map(\.range), ["A3:C3", "A4:C4"])
        let stale = await batch.approve(old.id)
        XCTAssertNil(stale, "The yes to three rows is void")
        let late = await batch.leaveOut("ST-1", from: old.id)
        XCTAssertNil(late)
        XCTAssertEqual(target.writes, 0)
        let again = await batch.observe()
        XCTAssertNil(again, "The row does not come back by itself")

        let third = await batch.leaveOut("ST-1", from: run.id)
        let last = try XCTUnwrap(third)
        let none = await batch.leaveOut("ST-3", from: last.id)
        XCTAssertNil(none, "One row stays")
        let pending = await batch.pendingReviewID
        XCTAssertEqual(pending, last.id)
        let done = await batch.approve(last.id)
        XCTAssertEqual(done?.phase, .done)
        XCTAssertEqual(target.state.rows, [mine, ["ST-3", "Ochre", "€948.00"], blank, blank])
        let undone = await batch.undo(last.id)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(target.state.rows, [mine, blank, blank, blank])
    }

    func testTakingARowOutOfAChangedTableEndsTheReview() async throws {
        let target = log([blank, blank, blank])
        let batch = batch(target, source())
        let first = await batch.observe()
        target.state.rows[0] = mine
        let revised = await batch.leaveOut("ST-2", from: try XCTUnwrap(first).id)
        XCTAssertNil(revised)
        let pending = await batch.pendingReviewID
        XCTAssertNil(pending)
        XCTAssertEqual(target.writes, 0)
    }

    func testAStoredNumberEqualsTheWrittenAmount() async {
        let target = log([["ST-1", "Nordlicht", "€1,240.00"], blank, blank])
        target.state.numbers = [0: [nil, nil, 1240]]
        let same = await batch(target, source()).observe()
        XCTAssertEqual(same?.preview.rows.map(\.caseID), ["ST-2", "ST-3"])
        target.state.numbers = [0: [nil, nil, 1240.004]]
        let other = await batch(target, source()).observe()
        XCTAssertEqual(other?.preview.leftOut.map(\.caseID), ["ST-1"])
        let german = await offered([["ST-1", "Nordlicht", "1.240,00 €"], blank, blank])
        XCTAssertEqual(german, ["ST-2", "ST-3"])
        // An ID that Numbers stored as a number is still the same ID.
        let numeric = log([["1,042", "Nordlicht", "€1,240.00"], blank])
        numeric.state.numbers = [0: [1042, nil, nil]]
        let known = await batch(numeric, source([["Nordlicht", "1042", "€1,240.00"], ["Ochre", "1043", "€2.00"]])).observe()
        XCTAssertEqual(known?.preview.rows.map(\.caseID), ["1043"])
        XCTAssertEqual(known?.face.text, "Finish this one?")
    }

    func testAHalfTypedRowOrTooLittleRoomMeansNoOffer() async {
        for rows in [[["ST-1", "", ""], blank, blank, blank], [blank, blank, blank, ["Total", "", "€5.00"]],
                     [mine, blank, blank], [blank, mine, blank, blank], [mine]] {
            let ids = await offered(rows)
            XCTAssertNil(ids, "\(rows)")
        }
    }

    func testTheOfferFollowsWhatThePersonTypes() async throws {
        let target = log([blank, blank, blank, blank])
        let from = source()
        let batch = batch(target, from)
        let first = await batch.observe()
        let old = try XCTUnwrap(first)
        target.state.rows[0] = ["ST-1", "", ""]
        let typing = await batch.observe()
        XCTAssertNil(typing)
        var pending = await batch.pendingReviewID
        XCTAssertNil(pending)
        target.state.rows[0] = ["ST-1", "Nordlicht", "€1,240.00"]
        let renewed = await batch.observe()
        XCTAssertEqual(renewed?.preview.rows.map(\.caseID), ["ST-2", "ST-3"])
        let stale = await batch.approve(old.id)
        XCTAssertNil(stale)
        from.state.rows.removeLast()
        let shorter = await batch.observe()
        XCTAssertEqual(shorter?.preview.rows.map(\.caseID), ["ST-2"])
        target.state.rows[1] = ["ST-2", "Fern Press", "€620.00"]
        let nothing = await batch.observe()
        XCTAssertNil(nothing)
        pending = await batch.pendingReviewID
        XCTAssertNil(pending)
        XCTAssertEqual(target.writes, 0)
    }

    func testANoHoldsForTheDayAndAStopUntilSomethingChanges() async throws {
        final class Day: @unchecked Sendable { var now = "a" }
        let day = Day()
        let target = log([blank, blank, blank, blank])
        let batch = batch(target, source(), today: { day.now })
        let first = await batch.observe()
        _ = await batch.dismiss(try XCTUnwrap(first).id)
        target.state.rows[0] = mine
        let quiet = await batch.observe()
        XCTAssertNil(quiet)
        day.now = "b"
        let tomorrow = await batch.observe()
        await batch.stop(try XCTUnwrap(tomorrow).id)
        let stopped = await batch.observe()
        XCTAssertNil(stopped)
        target.state.rows[0] = ["ST-9", "Other", "€1.00"]
        let changed = await batch.observe()
        XCTAssertNotNil(changed)
    }

    func testTheLimitNamesAndCorrectionsWork() async throws {
        let narrow = await batch(log([blank, blank]), source(), names: ["Ochre"], limit: AmountLimit(unit: "€", value: 1000)).observe()
        XCTAssertEqual(narrow?.preview.rows.map(\.caseID), ["ST-2"])
        XCTAssertEqual(narrow?.preview.leftOut.map(\.caseID), ["ST-1", "ST-3"])
        let none = await batch(log([blank, blank, blank]), source(), limit: AmountLimit(unit: "€", value: 1)).observe()
        XCTAssertNil(none)

        let book = RuleBook(url: nil)
        let target = log([mine, blank, blank, blank])
        let batch = TableBatch(table: target, source: source(), key: "Statement", mapping: mapping, limit: { book.limit })
        let first = await batch.observe()
        let revised = await batch.revise(try XCTUnwrap(first).id) { preview in
            var shorter = preview
            shorter.rows.removeLast()
            return shorter
        }
        XCTAssertEqual(revised?.face.text, "Finish these 2?")
        book.keep(AmountLimit(unit: "€", value: 1000))
        let limited = await batch.applyLimit(try XCTUnwrap(revised).id)
        let run = try XCTUnwrap(limited)
        XCTAssertTrue(run.isKnown)
        XCTAssertEqual(run.preview.rows.map(\.caseID), ["ST-2"])
        let done = await batch.approve(run.id)
        XCTAssertEqual(done?.phase, .done)
        XCTAssertEqual(target.state.rows, [mine, ["ST-2", "Fern Press", "€620.00"], blank, blank])
    }

    func testUndoKeepsThePersonsRows() async throws {
        let below = ["ST-8", "Below", "€8.00"], late = ["ST-7", "Late", "€7.00"]
        let target = log([mine, blank, blank, blank, below, blank])
        let batch = batch(target, source())
        let first = await batch.observe()
        let run = try XCTUnwrap(first)
        let done = await batch.approve(run.id)
        XCTAssertEqual(done?.phase, .done)
        target.state.rows[5] = late
        let undone = await batch.undo(run.id)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(target.state.rows, [mine, blank, blank, blank, below, late])
    }

    func testUndoRefusesARowThePersonEdited() async throws {
        let target = log([mine, blank, blank, blank])
        let batch = batch(target, source())
        let first = await batch.observe()
        let run = try XCTUnwrap(first)
        _ = await batch.approve(run.id)
        target.state.rows[2][1] = "Edited"
        let undone = await batch.undo(run.id)
        XCTAssertEqual(undone, .refused)
        XCTAssertEqual(target.state.rows[2], ["ST-2", "Edited", "€620.00"])
    }

    func testASourceThatChangesAfterTheYesWritesNothing() async throws {
        let target = log([mine, blank, blank, blank])
        let from = source()
        let batch = batch(target, from)
        let first = await batch.observe()
        from.state.rows[0][2] = "€9,999.00"
        let result = await batch.approve(try XCTUnwrap(first).id)
        XCTAssertEqual(result?.phase, .failed(1))
        XCTAssertEqual(target.writes, 0)
        XCTAssertEqual(target.state.rows, [mine, blank, blank, blank])
    }

    func testStopInTheMiddleKeepsTheFinishedRowsForUndo() async throws {
        let target = log([mine, blank, blank, blank])
        let batch = batch(target, source())
        let first = await batch.observe()
        let run = try XCTUnwrap(first)
        let result = await batch.approve(run.id) { progress in
            if progress.preview.verifiedCount == 1 { await batch.stop(progress.id) }
        }
        XCTAssertEqual(result?.phase, .stopped)
        XCTAssertEqual(target.state.rows.map { $0[0] }, ["ST-0", "ST-1", "", ""])
        let undone = await batch.undo(run.id)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(target.state.rows, [mine, blank, blank, blank])
    }

    func testAFailedReadBackEndsTheRun() async throws {
        let target = log([mine, blank, blank, blank])
        target.afterWrite = { [unowned target] n in if n == 2 { target.state.rows[2][2] = "€62.00" } }
        let batch = batch(target, source())
        let first = await batch.observe()
        let run = try XCTUnwrap(first)
        let result = await batch.approve(run.id)
        XCTAssertEqual(result?.phase, .failed(2))
        XCTAssertEqual(result?.preview.rows.map(\.state), [.verified, .failed, .pending])
        XCTAssertEqual(target.state.rows[3], blank)
        // Undo takes back the row that passed. The other one stays for the person to see.
        let undone = await batch.undo(run.id)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(target.state.rows, [mine, blank, ["ST-2", "Fern Press", "€62.00"], blank])
    }
}
