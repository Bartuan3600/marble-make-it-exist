import AppKit
import CoreText
import XCTest
@testable import PipCore

/// Work learned from rows the person typed from a PDF. All documents, people and companies are made up.
final class HabitTests: XCTestCase {
    private let monday = ISO8601DateFormatter().date(from: "2026-12-07T09:00:00Z")!
    private let headers = ["Note", "From", "Delivered", "PO"]
    private func day(_ n: Int) -> Date { monday.addingTimeInterval(Double(n) * 86_400) }

    /// Eti knows delivery notes only by name: it cannot finish them (`ProcessLibrary`).
    private func note(_ number: Int, _ sender: String = "Birch Logistics GmbH", on date: String = "3 November 2026") -> String {
        """
        \(sender)
        Delivery note
        Delivery note no.: DN-\(number)
        Sender: \(sender)
        Delivery date: \(date)
        Order no.: PO-\(number + 700)
        Please check the goods on arrival.
        """
    }
    private func row(_ number: Int, _ sender: String = "Birch Logistics GmbH", on date: String = "2026-11-03") -> [String] {
        ["DN-\(number)", sender, date, "PO-\(number + 700)"]
    }
    private func table(_ rows: [[String]], _ headers: [String]? = nil, name: String = "Goods in") -> TableState {
        let headers = headers ?? self.headers
        return TableState(documentID: "/Demo/Warehouse.numbers", sheet: "2026", table: name, headers: headers,
                          rows: rows + Array(repeating: Array(repeating: "", count: headers.count), count: 6))
    }
    private func file(_ name: String) -> URL { URL(fileURLWithPath: "/Demo/\(name).pdf") }
    private func signals(_ text: String, _ table: TableState, at now: Date) -> [ActivitySignal] {
        [ActivitySignal(at: now, bundleID: "com.apple.Preview", what: .document(file: file("open"), text: text)),
         ActivitySignal(at: now, bundleID: "numbers", what: .table(name: table.table, headers: table.headers))]
    }
    private func teach(_ book: HabitBook, _ text: String, _ row: [String], _ headers: [String]? = nil, at now: Date? = nil) -> HabitBook.Lesson {
        book.learn(row: 0, of: table([row], headers), from: [(file("paper"), text)], at: now ?? monday)
    }
    private func learned(_ book: HabitBook = HabitBook(url: nil)) throws -> (HabitBook, Habit) {
        XCTAssertEqual(teach(book, note(201), row(201)), .first)
        guard case .ready(let habit) = teach(book, note(202, "Elm Freight", on: "4 November 2026"), row(202, "Elm Freight", on: "2026-11-04"))
        else { throw CocoaError(.featureUnsupported) }
        return (book, habit)
    }

    // MARK: The live demo

    /// The demo's past is what the real code keeps after five notes typed on five Mondays. It must make the offer
    /// at once for the bundled PDF. ETC_WRITE_DEMO_HABITS=1 writes the file again.
    func testLiveDemoPastMakesTheOffer() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures")
        let saved = fixtures.appendingPathComponent("live-demo/habits.json")
        let headers = ["Note", "From", "Delivered", "Order"]
        if ProcessInfo.processInfo.environment["ETC_WRITE_DEMO_HABITS"] != nil {
            try? FileManager.default.removeItem(at: saved)
            let book = HabitBook(url: saved), senders = ["Birch Logistics", "Elm Freight", "Fern Cargo", "Ochre Haulage", "Elm Freight"]
            let days = ["5 October", "12 October", "19 October", "26 October", "2 November"]
            let iso = ["2026-10-05", "2026-10-12", "2026-10-19", "2026-10-26", "2026-11-02"]
            for n in 0..<5 {
                let text = "\(senders[n])\nDelivery note\nDelivery note no.: DN-\(181 + n * 4)\nSender: \(senders[n])\nDelivery date: \(days[n]) 2026\nOrder no.: PO-\(820 + n * 12)\nPlease check the goods on arrival. Fictional sample."
                XCTAssertNotEqual(book.learn(row: 0, of: table([["DN-\(181 + n * 4)", senders[n], iso[n], "PO-\(820 + n * 12)"]], headers),
                                             from: [(file("past-\(n)"), text)], at: try XCTUnwrap(ISO8601DateFormatter().date(from: iso[n] + "T09:00:00Z"))), .nothing)
            }
        }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try FileManager.default.copyItem(at: saved, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let book = HabitBook(url: copy)
        let pdf = fixtures.appendingPathComponent("delivery-notes/DN-201 Birch Logistics.pdf")
        let text = try XCTUnwrap(OpenedPDF.text(of: XCTUnwrap(OpenedPDF.Version(of: pdf))))
        let found = try XCTUnwrap(book.recognise(signals(text, table([], headers), at: monday), table: headers, now: monday))
        XCTAssertEqual(found.match.reasons.first, "You did this on 5 days, mostly on Mondays")
        XCTAssertTrue(found.match.process.canFinish)
    }

    // MARK: Learning

    func testTwoRowsTeachAKindOfWorkEtiCouldNotFinish() throws {
        let now = monday
        guard case .known(let before) = ProcessMatcher.recognise(signals(note(203), table([]), at: now), now: now) else { return XCTFail() }
        XCTAssertFalse(before.process.canFinish)

        let (book, habit) = try learned()
        XCTAssertEqual(habit.title, "Delivery note")
        XCTAssertEqual(habit.fields.map(\.header), headers)
        XCTAssertEqual(habit.fields.map { $0.labels[0] }, ["Delivery note no.", "Sender", "Delivery date", "Order no."])
        XCTAssertEqual(habit.fields.map(\.isKey), [true, false, false, false])
        XCTAssertEqual(habit.fields[2].kind, .day)

        let found = try XCTUnwrap(book.recognise(signals(note(203), table([row(201)]), at: now), table: headers, now: now))
        XCTAssertTrue(found.match.process.canFinish)
        XCTAssertEqual(found.match.reasons.first, "You did 2 of these yourself")
        XCTAssertEqual(found.match.columns?.map(\.destination), headers)
    }

    func testAKindOfPaperNobodyTaughtIsLearnedWithItsOwnTitle() throws {
        let columns = ["Report", "Lift", "Result"]
        func report(_ n: Int, _ lift: String, _ result: String) -> String {
            "Hazel Elevators\nMaintenance report\nReport no. MR-\(n)\nLift: \(lift)\nResult: \(result)"
        }
        let book = HabitBook(url: nil)
        XCTAssertEqual(teach(book, report(11, "North wing", "Passed"), ["MR-11", "North wing", "Passed"], columns), .first)
        guard case .ready(let habit) = teach(book, report(12, "Car park", "New cable"), ["MR-12", "Car park", "New cable"], columns)
        else { return XCTFail() }
        XCTAssertEqual(habit.title, "Maintenance report", "not the letterhead, which is on every paper of that company")
        XCTAssertEqual(habit.process?.name, "Log maintenance reports")
        XCTAssertNil(book.recognise(signals("Hazel Elevators\nInvoice\nInvoice no.: 12\nLift: North wing\nResult: Passed", table([], columns), at: monday),
                                    table: columns, now: monday), "another paper of the same company")
    }

    func testAmountsAreReadInAnyWriting() throws {
        let columns = ["Nr", "Cost"]
        func claim(_ n: Int, _ cost: String) -> String { "Repair estimate\nEstimate no.: RE-\(n)\nTotal cost: \(cost)" }
        let book = HabitBook(url: nil)
        _ = teach(book, claim(1, "€1,240.00"), ["RE-1", "€1,240.00"], columns)
        guard case .ready(let habit) = teach(book, claim(2, "980,50 EUR"), ["RE-2", "€980.50"], columns) else { return XCTFail() }
        XCTAssertEqual(habit.fields[1].kind, .amount)
        XCTAssertEqual(ProcessDocuments.values(in: claim(3, "EUR 2.315,50"), try XCTUnwrap(habit.process)), .success(["RE-3", "€2,315.50"]))
    }

    func testDatesTypedAsWrittenStayAsWritten() throws {
        let columns = ["Note", "Delivered"]
        let book = HabitBook(url: nil)
        _ = teach(book, note(1), ["DN-1", "3 November 2026"], columns)
        guard case .ready(let habit) = teach(book, note(2, on: "5 November 2026"), ["DN-2", "5 November 2026"], columns) else { return XCTFail() }
        XCTAssertEqual(ProcessDocuments.values(in: note(3, on: "9 December 2026"), try XCTUnwrap(habit.process)), .success(["DN-3", "9 December 2026"]))
    }

    func testOrderNumbersOfDigitsAreNotAmounts() throws {
        let columns = ["Note", "Order"]
        func paper(_ n: Int, _ order: String) -> String { "Delivery note\nDelivery note no.: DN-\(n)\nOrder no.: \(order)" }
        let book = HabitBook(url: nil)
        _ = teach(book, paper(1, "88123"), ["DN-1", "88123"], columns)
        guard case .ready(let habit) = teach(book, paper(2, "88124"), ["DN-2", "88124"], columns) else { return XCTFail() }
        XCTAssertEqual(ProcessDocuments.values(in: paper(3, "90001"), try XCTUnwrap(habit.process)), .success(["DN-3", "90001"]))
    }

    /// Two dates are the same in the first note. Only the second one tells which the person copies.
    func testACoincidenceIsSortedOutByTheNextRow() throws {
        let columns = ["Note", "Arrived"]
        func paper(_ n: Int, _ sent: String, _ arrived: String) -> String {
            "Delivery note\nDelivery note no.: DN-\(n)\nShipped: \(sent)\nReceived: \(arrived)"
        }
        let book = HabitBook(url: nil)
        _ = teach(book, paper(1, "3 November 2026", "3 November 2026"), ["DN-1", "2026-11-03"], columns)
        guard case .ready(let habit) = teach(book, paper(2, "4 November 2026", "6 November 2026"), ["DN-2", "2026-11-06"], columns) else { return XCTFail() }
        XCTAssertEqual(habit.fields[1].labels, ["Received"])
    }

    /// Both labels always had the same value. If they ever differ, the file is left out and named, not guessed.
    func testLabelsThatAlwaysAgreedAreNotGuessedWhenTheyDiffer() throws {
        let columns = ["Nr", "Cost"]
        func paper(_ n: Int, _ total: String, _ due: String) -> String { "Repair estimate\nEstimate no.: RE-\(n)\nTotal: \(total)\nAmount due: \(due)" }
        let book = HabitBook(url: nil)
        _ = teach(book, paper(1, "€5.00", "€5.00"), ["RE-1", "€5.00"], columns)
        guard case .ready(let habit) = teach(book, paper(2, "€7.00", "€7.00"), ["RE-2", "€7.00"], columns) else { return XCTFail() }
        guard case .failure(let problem) = ProcessDocuments.values(in: paper(3, "€9.00", "€4.00"), try XCTUnwrap(habit.process)) else { return XCTFail() }
        XCTAssertTrue(problem.reason.hasPrefix("two values for"), problem.reason)
    }

    func testAnotherSendersLabelIsLearnedFromOneMoreRow() throws {
        let (book, habit) = try learned()
        let other = "Delivery note\nDelivery note no.: DN-300\nShipper: Fern Cargo\nDelivery date: 5 November 2026\nOrder no.: PO-9"
        XCTAssertEqual(ProcessDocuments.values(in: other, try XCTUnwrap(habit.process)), .failure(.init(reason: "no Sender")))
        guard case .ready(let wider) = teach(book, other, ["DN-300", "Fern Cargo", "2026-11-05", "PO-9"]) else { return XCTFail() }
        XCTAssertEqual(wider.id, habit.id)
        XCTAssertEqual(wider.fields[1].labels, ["Sender", "Shipper"])
        XCTAssertEqual(book.all.count, 1)
    }

    // MARK: What must not teach anything

    func testARowThatIsNotFromTheDocumentTeachesNothing() {
        let book = HabitBook(url: nil)
        XCTAssertEqual(teach(book, note(201), ["DN-201", "Birch Logistics GmbH", "2026-11-03", "open"]), .nothing, "one cell is the person's own")
        XCTAssertEqual(teach(book, note(201), row(999)), .nothing)
        XCTAssertEqual(teach(book, "Dear Sam,\nthanks for lunch.", row(201)), .nothing)
        XCTAssertTrue(book.all.isEmpty)
    }

    func testTheSameDocumentTwiceIsOneExample() {
        let book = HabitBook(url: nil)
        XCTAssertEqual(teach(book, note(201), row(201)), .first)
        XCTAssertEqual(teach(book, note(201), row(201)), .nothing)
        XCTAssertTrue(book.all.isEmpty)
    }

    func testTwoOpenDocumentsThatBothFitTeachNothing() {
        let book = HabitBook(url: nil)
        let lesson = book.learn(row: 0, of: table([row(201)]), from: [(file("a"), note(201)), (file("b"), note(201) + "\nCopy")], at: monday)
        XCTAssertEqual(lesson, .nothing)
    }

    func testWorkEtiCanFinishAlreadyNeedsNoLesson() {
        let columns = ["Statement", "Insurer", "Period", "Commission"]
        let text = "Commission statement\nStatement no.: COM-1\nInsurer: Nordlicht\nPeriod: Nov 2026\nCommission: €5.00"
        XCTAssertEqual(teach(HabitBook(url: nil), text, ["COM-1", "Nordlicht", "Nov 2026", "€5.00"], columns), .nothing)
    }

    func testAPrintedMailAndAReminderAreNotTheDocument() throws {
        let (book, _) = try learned()
        let now = monday, open = table([])
        XCTAssertNil(book.recognise(signals("From: Ida\nSubject: Delivery note\n" + note(205), open, at: now), table: headers, now: now))
        XCTAssertNil(book.recognise(signals("Payment reminder\n" + note(205), open, at: now), table: headers, now: now))
        XCTAssertNil(book.recognise(signals(note(205), table([], ["Note", "From"]), at: now), table: ["Note", "From"], now: now), "another table")
    }

    func testOnlyOneFinishedRowIsTheWorkOfAPerson() {
        let empty = table([]), half = table([["DN-1", "Birch", "", ""]]), one = table([row(1)]), two = table([row(1), row(2)])
        XCTAssertNil(HabitBook.finished(empty, half))
        XCTAssertEqual(HabitBook.finished(half, one), 0)
        XCTAssertEqual(HabitBook.finished(one, two), 1)
        XCTAssertNil(HabitBook.finished(empty, two), "pasted or filled by Eti")
        XCTAssertNil(HabitBook.finished(one, one))
        XCTAssertNil(HabitBook.finished(two, one), "a row was cleared")
        XCTAssertNil(HabitBook.finished(empty, table([row(1)], name: "Other")))
    }

    // MARK: When it is offered

    func testNewWorkIsOfferedInTheSameSittingOnlyAndUsualWorkAtOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("habits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("habits.json")
        let (book, habit) = try learned(HabitBook(url: url))
        func offers(_ book: HabitBook, at now: Date) -> Bool {
            book.recognise(signals(note(205), table([]), at: now), table: headers, now: now) != nil
        }
        XCTAssertTrue(offers(book, at: monday))

        var later = HabitBook(url: url)
        XCTAssertEqual(later.all.count, 1)
        XCTAssertFalse(offers(later, at: day(7)), "two rows on one day are not a habit yet")
        XCTAssertNotNil(later.recognise(signals(note(205), table([]), at: day(7)), table: nil, now: day(7)), "but the paper is known")

        XCTAssertNotEqual(teach(later, note(206), row(206), at: day(7)), .nothing)
        later = HabitBook(url: url)
        XCTAssertTrue(offers(later, at: day(14)), "three documents on two days")

        XCTAssertTrue(later.answer(.undo, to: habit.id, at: day(14)))
        XCTAssertFalse(offers(later, at: day(14)))
        XCTAssertTrue(later.answer(.yes, to: KnownProcess.learned + habit.id, at: day(14)))
        XCTAssertTrue(offers(HabitBook(url: url), at: day(21)), "a yes makes it usual again")
    }

    func testTwoRefusalsInARowMeanTwoQuietWeeks() throws {
        let (book, habit) = try learned()
        func offers(_ now: Date) -> Bool { book.recognise(signals(note(205), table([]), at: now), table: headers, now: now) != nil }
        book.answer(.no, to: habit.id, at: monday)
        book.answer(.yes, to: habit.id, at: monday)
        book.answer(.no, to: habit.id, at: monday)
        XCTAssertTrue(offers(day(1)))
        book.answer(.no, to: habit.id, at: day(1))
        XCTAssertFalse(offers(day(2)))
        XCTAssertFalse(offers(day(14)))
        XCTAssertTrue(offers(day(15)))
        book.answer(.no, to: habit.id, at: day(15)); book.answer(.no, to: habit.id, at: day(15))
        book.set(habit.id, on: false); book.set(habit.id, on: true)
        XCTAssertTrue(offers(day(16)), "switched on by hand")
    }

    func testTheWeekdayIsSaidOnlyWhenItIsClear() throws {
        let (book, _) = try learned()
        XCTAssertNil(book.all[0].weekday)
        for week in 1...3 { _ = teach(book, note(300 + week), row(300 + week), at: day(7 * week)) }
        XCTAssertEqual(book.all[0].weekday, 2)
        XCTAssertEqual(book.all[0].reason, "You did this on 4 days, mostly on Mondays")
        _ = teach(book, note(310), row(310), at: day(23)); _ = teach(book, note(311), row(311), at: day(24))
        XCTAssertNil(book.all[0].weekday)
    }

    // MARK: The file

    func testTheFileHoldsNoValueAndNoTextOfAnUnclearRow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("habits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("habits.json")
        let book = HabitBook(url: url)
        _ = teach(book, note(201), row(201))
        var text = try String(contentsOf: url, encoding: .utf8)
        for word in ["DN-201", "Birch", "2026-11-03", "PO-901", "Sender", "Delivery note"] { XCTAssertFalse(text.contains(word), word) }
        _ = teach(book, note(202, "Elm Freight"), row(202, "Elm Freight"))
        text = try String(contentsOf: url, encoding: .utf8)
        for word in ["DN-20", "Birch", "Elm", "2026-11-03", "PO-90", "/Demo"] { XCTAssertFalse(text.contains(word), word) }
        XCTAssertTrue(text.contains("Sender"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)

        let id = try XCTUnwrap(book.all.first).id
        XCTAssertTrue(book.forget(id))
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("Sender"))
    }

    func testOffMeansNothingIsLearnedOrOffered() throws {
        let (book, _) = try learned()
        book.learns(false)
        XCTAssertNil(book.recognise(signals(note(205), table([]), at: monday), table: headers, now: monday))
        XCTAssertEqual(teach(book, note(206), row(206)), .nothing)
        book.learns(true)
        XCTAssertNotNil(book.recognise(signals(note(205), table([]), at: monday), table: headers, now: monday))
    }

    // MARK: From real PDF files to the table, with the engine that writes

    func testTheRestOfTheFolderIsOfferedFilledAndTakenBack() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("habit-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let senders = ["Birch Logistics GmbH", "Elm Freight", "Fern Cargo", "Ochre Haulage"]
        let files = try senders.enumerated().map { try pdf(dir, "note-\($0.offset)", note(201 + $0.offset, $0.element)) }
        try pdf(dir, "invoice", "Invoice\nInvoice no.: 7\nSender: Elm Freight\nDelivery date: 3 November 2026\nOrder no.: PO-1")

        let book = HabitBook(url: nil)
        var sheet = table([])
        for n in 0..<2 {
            sheet.rows[n] = row(201 + n, senders[n])
            _ = book.learn(row: n, of: sheet, from: [(files[n], try PDFFields.text(of: files[n]))], at: monday)
        }
        let text = try PDFFields.text(of: files[1])
        let found = try XCTUnwrap(book.recognise(signals(text, sheet, at: monday), table: headers, now: monday))
        let process = found.match.process
        let source = try ProcessDocuments(process: process, files: ActivityLog.siblings(of: files[1]))
        let goods = MemorySheet(sheet)
        let batch = TableBatch(table: goods, source: source, key: try XCTUnwrap(process.key).name, mapping: found.match.columns, today: { "x" })
        let observed = await batch.observe()
        let review = try XCTUnwrap(observed)
        XCTAssertEqual(review.preview.rows.map(\.values), [row(203, senders[2]), row(204, senders[3])])
        let done = await batch.approve(review.id)
        XCTAssertEqual(done?.phase, .done)
        XCTAssertEqual(try goods.read().rows.prefix(5).map { $0[0] }, ["DN-201", "DN-202", "DN-203", "DN-204", ""])
        let undone = await batch.undo(review.id)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(try goods.read(), sheet)
    }

    /// The PDFs the README tells people to try, typed exactly as they are written.
    func testTheSampleNotesTeachAndGiveTheOtherThree() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures/delivery-notes")
        let files = ActivityLog.siblings(of: folder.appendingPathComponent("DN-201 Birch Logistics.pdf"))
        XCTAssertEqual(files.count, 5)
        let columns = ["Note", "From", "Delivered", "Order"], book = HabitBook(url: nil)
        let typed = [["DN-201", "Birch Logistics", "3 November 2026", "PO-881"], ["DN-202", "Elm Freight", "4 November 2026", "PO-884"]]
        XCTAssertEqual(teach(book, try PDFFields.text(of: files[0]), typed[0], columns), .first)
        guard case .ready(let habit) = teach(book, try PDFFields.text(of: files[1]), typed[1], columns) else { return XCTFail() }
        let reading = try ProcessDocuments(process: XCTUnwrap(habit.process), files: files).reading()
        XCTAssertEqual(reading.skipped, [])
        XCTAssertEqual(reading.rows.map(\.values).last, ["DN-205", "Birch Logistics", "10 November 2026", "PO-897"])
        XCTAssertEqual(reading.rows.count, 5)
    }

    @discardableResult
    private func pdf(_ dir: URL, _ name: String, _ text: String) throws -> URL {
        let url = dir.appendingPathComponent(name + ".pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for (i, line) in text.split(separator: "\n").enumerated() {
            context.textPosition = CGPoint(x: 72, y: 720 - CGFloat(i) * 28)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
                string: String(line), attributes: [.font: NSFont(name: "Helvetica", size: 14)!])), context)
        }
        context.endPDFPage()
        context.closePDF()
        return url
    }
}

private final class MemorySheet: TableWriter, @unchecked Sendable {
    private let lock = NSLock()
    private var state: TableState
    init(_ state: TableState) { self.state = state }
    func read() throws -> TableState { lock.withLock { state } }
    func replace(row: Int, expected: TableState, with values: [String]) throws {
        try lock.withLock {
            guard state == expected else { throw CocoaError(.fileWriteUnknown) }
            state.rows[row - 2] = values
        }
    }
}
