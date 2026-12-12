// Real TableBatch and Instruction, fictional records in temporary JSON files.
// The tests read the files independently of the trace. No desktop app or microphone.
import Foundation

private enum Check: Error { case unexpected, stale }

private struct Fixture: TableWriter {
    let url: URL
    var interruptReadback = false

    func read() throws -> TableState {
        try JSONDecoder().decode(TableState.self, from: Data(contentsOf: url))
    }

    func save(_ table: TableState) throws {
        try JSONEncoder().encode(table).write(to: url, options: .atomic)
    }

    func replace(row: Int, expected: TableState, with values: [String]) throws {
        var table = try read()
        guard table == expected else { throw Check.stale }
        table.rows[row - 2] = values
        try save(table)
        if interruptReadback && row == 4 && !values[0].isEmpty {
            // Simulate an outside edit before the adapter reads the new cells.
            table.rows[row - 2][1] = "External edit"
            try save(table)
        }
    }
}

@main
private enum DecisionCheck: String, CaseIterable {
    case corrected, reordered, ambiguous, mismatch, stopped, edited

    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        for scenario in allCases {
            print("trial \(scenario.rawValue)")
            try await scenario.run(in: dir)
        }
    }

    private func run(in dir: URL) async throws {
        let source = Fixture(url: dir.appendingPathComponent("source"))
        let target = Fixture(url: dir.appendingPathComponent("bookings"), interruptReadback: self == .mismatch)
        let rows = [["R21", "Maple", self == .ambiguous ? "Maple" : "Dana", "2026-12-14"],
                    ["R77", "Ash", "Lee", "2026-12-15"], ["R92", "Oak", "Mo", "2026-12-17"],
                    ["R93", "Ivy", "Bea", "2026-12-18"]]
        let input = TableState(documentID: "Workshop", sheet: "Rooms", table: "Source",
                               headers: ["Ref", "Room", "Host", "Date"], rows: rows)
        let empty = ["", "", "", ""]
        var example = TableState(documentID: "Private", sheet: "Visits", table: "Desk",
                                 headers: ["ID", "A", "B", "Date"], rows: Array(repeating: empty, count: 4))
        try source.save(input)
        try target.save(example)
        let batch = TableBatch(table: target, source: source, key: "Ref")
        guard await batch.observe() == nil else { throw Check.unexpected }
        var expected = rows
        if self == .reordered {
            for i in rows.indices { expected[i].swapAt(1, 2) }
        }
        example.rows[0] = expected[0]
        try target.save(example)
        let first = await batch.observe()
        guard try target.read() == example, await batch.observe() == nil else { throw Check.unexpected }
        if self == .ambiguous {
            guard first == nil, try target.read() == example else { throw Check.unexpected }
            return
        }
        guard var review = first, review.preview.rows.map(\.values) == Array(expected.dropFirst()) else {
            throw Check.unexpected
        }
        if self == .corrected {
            let text = "Yes, but skip the last one and use Wednesday."
            expected[1][3] = "2026-12-16"
            expected[2][3] = "2026-12-16"
            expected[3] = empty
            guard let request = Instruction(text, for: .table(review.id)),
                  let today = DayDate(iso: "2026-12-14"),
                  case let .review(revised) = await batch.respond(to: request, today: today),
                  revised.preview.rows.map(\.values) == Array(expected[1...2]),
                  await batch.approve(review.id) == nil, try target.read() == example else { throw Check.unexpected }
            review = revised
        }
        let id = review.id
        guard let result = await batch.approve(id, progress: { run in
            if self == .stopped && run.preview.verifiedCount == 1 { await batch.stop(id) }
        }) else { throw Check.unexpected }
        var afterUndo = example
        switch self {
        case .mismatch:
            expected[2][1] = "External edit"
            expected[3] = empty
            afterUndo.rows[2] = expected[2]
            guard result.phase == .failed(2), result.preview.verifiedCount == 1 else { throw Check.unexpected }
        case .stopped:
            expected[2] = empty
            expected[3] = empty
            guard result.phase == .stopped, result.preview.verifiedCount == 1 else { throw Check.unexpected }
        default:
            guard result.phase == .done, result.preview.verifiedCount == (self == .corrected ? 2 : 3)
            else { throw Check.unexpected }
        }
        var saved = try target.read()
        guard saved.rows == expected, try source.read() == input else { throw Check.unexpected }
        if self == .edited {
            saved.rows[1][1] = "Edited later"
            try target.save(saved)
            guard await batch.undo(id) == .refused, try target.read() == saved else { throw Check.unexpected }
        } else {
            guard await batch.undo(id) == .removed, try target.read() == afterUndo else { throw Check.unexpected }
        }
    }
}
