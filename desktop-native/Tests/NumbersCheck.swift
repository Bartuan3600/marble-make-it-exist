// Interactive integration check. Ships only with the test sources, outside the app.
import Foundation

@main
struct NumbersCheck {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    // Numbers picks the filename. The single-use folder belongs to the launcher.
    static func workshop(directory: URL, file: URL) throws -> URL {
        let folder = directory.standardizedFileURL
        let book = file.standardizedFileURL
        let temporary = URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath()
        guard folder.deletingLastPathComponent().path == temporary.path,
              folder.lastPathComponent.hasPrefix("Etc-Numbers."),
              book.pathExtension == "numbers",
              book.deletingLastPathComponent().path == folder.path,
              book.resolvingSymlinksInPath().path == book.path,
              FileManager.default.fileExists(atPath: book.path)
        else { throw Failure("Expected this run’s saved Numbers workshop.") }
        return book
    }

    static func main() async {
        do {
            guard CommandLine.arguments.count == 2 else { throw Failure("Run NumbersCheck.command.") }
            let binary = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            let file = try workshop(directory: binary.deletingLastPathComponent(),
                                    file: URL(fileURLWithPath: CommandLine.arguments[1]))
            let source = try NumbersDocument(file: file, sheet: "Workshop", table: "Jobs")
            let desk = try NumbersDocument(file: file, sheet: "Workshop", table: "Desk")
            try await check(source: source, desk: desk, ask: answer)
        } catch {
            print("Check stopped. \(error) Inspect the test sheet before trying again.")
            exit(1)
        }
    }

    // The adapter refuses background edits. Bring Numbers back after the tester
    // answers in Terminal. It still checks the exact file, sheet, table and cells.
    static func answer(_ prompt: String) -> String? {
        print(prompt)
        guard let input = readLine() else { return nil }
        let activate = Process()
        activate.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        activate.arguments = ["-e", "tell application id \"com.apple.Numbers\" to activate"]
        do { try activate.run() } catch { return nil }
        activate.waitUntilExit()
        return activate.terminationStatus == 0 ? input : nil
    }

    static func check(source: any TableReader, desk: any TableWriter,
                      ask: @Sendable (String) -> String?) async throws {
        let data = try source.read()
        let blank = try desk.read()
        guard data.headers == ["Ticket", "Studio", "Lead"],
              data.rows == [["K19", "Birch", "Ira"], ["J24", "Reed", "Asha"],
                            ["N36", "Cedar", "Kim"], ["V58", "Aster", "Mika"]],
              blank.headers == ["Reference", "First", "Second"],
              blank.rows == Array(repeating: ["", "", ""], count: 4)
        else { throw Failure("The expected blank Desk table wasn’t found.") }
        let batch = TableBatch(table: desk, source: source, key: "Ticket", today: { "trial" })
        guard await batch.observe() == nil else { throw Failure("Unexpected offer before the example.") }
        guard ask("Enter K19, Birch, Ira in Desk row 2, one value per cell. You can swap Birch and Ira. Commit the last cell, then press Return here.") != nil else { return }
        let before = try desk.read()
        guard try source.read() == data, before.rows.dropFirst() == blank.rows.dropFirst(),
              let example = before.rows.first, Set(example) == Set(data.rows[0]),
              let proposal = await batch.observe(), try desk.read() == before
        else { throw Failure("No unambiguous single demonstration. Nothing approved.") }

        // Check the prediction independently. The product never receives this ordering.
        let order = example.compactMap { data.rows[0].firstIndex(of: $0) }
        let expected = data.rows.dropFirst().map { row in order.map { row[$0] } }
        guard proposal.preview.rows.map(\.values) == expected, proposal.phase == .review
        else { throw Failure("The preview didn’t match the example. Nothing approved.") }
        print("Review \(proposal.preview.destination)")
        for row in proposal.preview.rows { print(row.range, row.values.joined(separator: "  ·  ")) }
        guard ask("Type SAVE to approve these three rows. Anything else cancels.") == "SAVE" else {
            await batch.stop(proposal.id)
            print("Cancelled before writing.")
            return
        }
        let result = await batch.approve(proposal.id) { run in
            if run.phase == .working(1), run.preview.verifiedCount == 1,
               ask("First row verified. Type MORE here to finish, or press Return to test Stop.") != "MORE" {
                await batch.stop(proposal.id)
            }
        }
        guard let result else { throw Failure("The approval expired.") }
        let count = result.preview.verifiedCount
        guard (result.phase == .done && count == 3) || (result.phase == .stopped && count == 1)
        else { throw Failure("The run ended at \(result.phase), with \(count) verified.") }
        var saved = before
        saved.rows.replaceSubrange(1...count, with: expected.prefix(count))
        guard try desk.read() == saved, try source.read() == data else { throw Failure("Read-back mismatch.") }
        print("Verified \(count) new row(s). The example and source are intact.")
        guard ask("Type UNDO to remove only these verified rows.") == "UNDO" else { return }
        guard await batch.undo(proposal.id) == .removed, try desk.read() == before, try source.read() == data
        else { throw Failure("Undo refused or could not be verified.") }
        print("Passed. Undo restored the exact table values, including your example.")
    }
}
