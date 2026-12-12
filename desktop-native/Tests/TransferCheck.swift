// Standalone proof with real temporary files. No Numbers, Mail or other apps.
// Compile with Sources/PipCore/TableTransfer.swift. All inputs are fictional.
import Foundation

private enum Check: Error { case invalid, changed, failed(String) }

/// Only for this private, single-process trial. TSV here means literal plain text with LF endings.
private struct FileTable: TableWriter {
    let url: URL

    func read() throws -> TableState {
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let grid = lines.map { $0.components(separatedBy: "\t") }
        guard let headers = grid.first else { throw Check.invalid }
        return TableState(documentID: url.path, sheet: "Workshop", table: url.lastPathComponent,
                          headers: headers, rows: Array(grid.dropFirst()))
    }

    func replace(row: Int, expected: TableState, with values: [String]) throws {
        var grid = try read()
        guard grid == expected, grid.rows.indices.contains(row - 2), values.count == grid.headers.count else {
            throw Check.changed
        }
        grid.rows[row - 2] = values
        let text = ([grid.headers] + grid.rows).map { $0.joined(separator: "\t") }.joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

@main
struct TransferCheck {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Pip-Trial-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let input = FileTable(url: directory.appendingPathComponent("Bookings.tsv"))
        let data = "Ref\tRoom\tHost\tNote\nR21\tMaple\tDana\tLate\nR77\tAsh\tLee\tEarly\nR92\tOak\tMo\tLate\n"
        try data.write(to: input.url, atomically: false, encoding: .utf8)
        let target = FileTable(url: directory.appendingPathComponent("Desk.tsv"))
        let blank = "Index\tFirst\tSecond\n\t\t\n\t\t\n\t\t\n"

        for (name, example, expected) in [
            ("RoomFirst", ["R21", "Maple", "Dana"], [["R77", "Ash", "Lee"], ["R92", "Oak", "Mo"]]),
            ("HostFirst", ["R21", "Dana", "Maple"], [["R77", "Lee", "Ash"], ["R92", "Mo", "Oak"]])
        ] {
            try blank.write(to: target.url, atomically: true, encoding: .utf8)
            let batch = TableBatch(table: target, source: input, key: "Ref", today: { "trial" })
            guard await batch.observe() == nil else { throw Check.failed("Spoke too soon") }
            try target.replace(row: 2, expected: target.read(), with: example)
            let before = try Data(contentsOf: target.url)
            guard let review = await batch.observe(), review.preview.rows.map(\.values) == expected,
                  try Data(contentsOf: target.url) == before else { throw Check.failed("Unexpected preview or early write") }
            try before.write(to: directory.appendingPathComponent("\(name)-before.tsv"))
            // The test supplies explicit approval. It never uses an external account or document.
            let result = await batch.approve(review.id)
            guard result?.phase == .done, result?.preview.verifiedCount == 2,
                  try target.read().rows == [example] + expected else { throw Check.failed("Readback mismatch") }
            try FileManager.default.copyItem(at: target.url, to: directory.appendingPathComponent("\(name)-saved.tsv"))
            guard await batch.undo(review.id) == .removed, try Data(contentsOf: target.url) == before,
                  try String(contentsOf: input.url, encoding: .utf8) == data else { throw Check.failed("Undo mismatch") }
            try FileManager.default.copyItem(at: target.url, to: directory.appendingPathComponent("\(name)-undone.tsv"))
            print("\(name) passed. Next row \(expected[0]). Two rows confirmed and Undo restored the file.")
        }
        // A separate opt-in trial. Only the fixture writer can change this file.
        let study = FileTable(url: directory.appendingPathComponent("Silent.tsv"))
        try blank.write(to: study.url, atomically: true, encoding: .utf8)
        var silent = TableShadow()
        silent.select(row: 2, key: "Ref", source: input, target: study)
        try study.replace(row: 2, expected: study.read(), with: ["Dana", "R21", "Maple"])
        guard silent.readBack(source: input, target: study) == .example else { throw Check.failed("No example") }
        silent.select(row: 3, key: "Ref", source: input, target: study)
        silent.interrupt()
        silent.select(row: 4, key: "Ref", source: input, target: study)
        try study.replace(row: 3, expected: study.read(), with: ["Mo", "R92", "Oak"])
        let filled = try Data(contentsOf: study.url)
        guard silent.readBack(source: input, target: study) == .matched,
              silent.readBack(source: input, target: study) == .ignored,
              try Data(contentsOf: study.url) == filled else { throw Check.failed("Silent readback") }
        print("Silent trial passed. Returned to R92, matched the exact row once, file unchanged.")
        try await checkLearning(in: directory)
        print("Evidence \(directory.path)")
    }

    private static func checkLearning(in directory: URL) async throws {
        let input = FileTable(url: directory.appendingPathComponent("Walks.tsv"))
        let data = "Mark\tStart\tEnd\tDay\nK5\tPark\tPark\t2028-01-15\nR9\tHouse\tRose\t2028-06-10\nH1\tPeak\tBeach\t2028-12-13\n"
        try data.write(to: input.url, atomically: true, encoding: .utf8)
        for (name, example, choice, expected) in [
            ("Start", "Park", TableQuestion.Choice.first, ["House", "Peak"]),
            ("End", "Park", .second, ["Rose", "Beach"]),
            ("Day", "2028-01-15", .first, ["10.06.2028", "13.12.2028"])
        ] {
            let log = FileTable(url: directory.appendingPathComponent("\(name).tsv"))
            try "Mark\tEntry\n\t\n\t\n\t\n".write(to: log.url, atomically: true, encoding: .utf8)
            let batch = TableBatch(table: log, source: input, key: "Mark", today: { "trial" })
            _ = await batch.observe()
            try log.replace(row: 2, expected: log.read(), with: ["K5", example])
            if name == "Day" {
                guard let first = await batch.observe(), first.question == nil else { throw Check.invalid }
                try log.replace(row: 2, expected: log.read(), with: ["K5", "15.01.2028"])
            }
            let before = try Data(contentsOf: log.url)
            let rows = [["R9", expected[0]], ["H1", expected[1]]]
            guard let ask = await batch.observe(), ask.question != nil, ask.preview.rows.isEmpty,
                  await batch.approve(ask.id) == nil,
                  let review = await batch.answer(ask.id, choice: choice), review.id != ask.id,
                  review.preview.rows.map(\.values) == rows, try Data(contentsOf: log.url) == before,
                  await batch.approve(review.id)?.preview.verifiedCount == 2,
                  Array(try log.read().rows.dropFirst()) == rows else { throw Check.failed(name) }
            try FileManager.default.copyItem(at: log.url, to: directory.appendingPathComponent("\(name)-saved.tsv"))
            guard await batch.undo(review.id) == .removed, try Data(contentsOf: log.url) == before,
                  try String(contentsOf: input.url, encoding: .utf8) == data else { throw Check.failed("Undo \(name)") }
            print("\(name) passed. Answer produced \(expected). Approved two rows. Undo restored the file.")
        }
    }
}
