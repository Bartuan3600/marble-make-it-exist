import Foundation
import XCTest
@testable import PipCore

final class TextEditTests: XCTestCase {
    let source = "ID\tName\tRoom\nR1\tÉva\tOak\nR2\tImani\tAsh\nR3\tNoa\tElm\n\nRef\tPlace\tHost"
    let example = "\nR1\tOak\tÉva"
    let tail = "\nR2\tAsh\tImani\nR3\tElm\tNoa"
    let url = URL(fileURLWithPath: "/tmp/Check-in.txt")

    private func session(_ editor: Editor) throws -> TableBatch {
        let list = try TextEditList(file: url, editor: editor)
        return TableBatch(table: list, source: list.source, key: list.key, today: { "test" })
    }

    func testOpeningExplicitListAndDemonstratingLaterBothWork() async throws {
        for newline in ["", "\n"] {
            for late in [true, false] {
                let editor = Editor(source + (late ? example : "") + newline)
                let batch = try session(editor)
                let initial = await batch.observe()
                XCTAssertNil(initial)
                editor.text = source + example + newline
                let review = late ? await batch.prepare() : await batch.observe()
                let run = try XCTUnwrap(review)
                XCTAssertEqual(run.preview.rows.map(\.values), [["R2","Ash","Imani"],["R3","Elm","Noa"]])
                XCTAssertTrue(editor.edits.isEmpty)
                let done = await batch.approve(run.id)
                XCTAssertEqual(done?.preview.verifiedCount, 2)
                XCTAssertEqual(editor.text, source + example + tail + newline)
                let stale = await batch.approve(run.id)
                XCTAssertNil(stale)
                let undo = await batch.undo(run.id)
                XCTAssertEqual(undo, .removed)
                XCTAssertEqual(editor.text, source + example + newline)
                XCTAssertEqual(editor.edits.count, 4)
                let replay = await batch.undo(run.id)
                XCTAssertEqual(replay, .refused)
            }
        }
    }

    func testRejectsAmbiguousOrUnusableLists() async throws {
        for text in [source + "\nR1\tOak", source + "\nR1\tOak\tÉva\n\nNotes", "password",
                     (source + example).replacingOccurrences(of: "R2", with: "R1"),
                     source.replacingOccurrences(of: "Imani", with: "=bad") + example,
                     source.replacingOccurrences(of: "R2", with: "R2\r") + example,
                     source.replacingOccurrences(of: "Room", with: "Name") + example,
                     source + example + String(repeating: "x", count: 70_000)] {
            let editor = Editor(text)
            if let batch = try? session(editor) {
                let result = await batch.prepare()
                XCTAssertNil(result)
            }
            XCTAssertTrue(editor.edits.isEmpty)
        }
        let editor = Editor(source + example)
        XCTAssertThrowsError(try TextEditList(file: url.appendingPathExtension("rtf"), editor: editor))
        XCTAssertThrowsError(try TextEditList(file: URL(string: "https://example.invalid/in.txt")!, editor: editor))
    }

    func testChangedFocusSourceOrDestinationNeverWrites() async throws {
        for mode in 0...3 {
            let editor = Editor(source + example)
            let batch = try session(editor)
            let pending = await batch.prepare()
            let id = try XCTUnwrap(pending?.id)
            switch mode {
            case 0: editor.focused = false
            case 1: editor.text = editor.text.replacingOccurrences(of: "Imani", with: "Zoe")
            case 2: editor.text += "\nmanual"
            default: editor.rejectChange = true
            }
            let done = await batch.approve(id)
            XCTAssertEqual(done?.preview.verifiedCount, 0)
            XCTAssertTrue(editor.edits.isEmpty)
        }
    }

    func testStopAndHumanEditProtectManualWork() async throws {
        let editor = Editor(source + example)
        let batch = try session(editor)
        let pending = await batch.prepare()
        let id = try XCTUnwrap(pending?.id)
        let done = await batch.approve(id) { progress in
            if progress.preview.verifiedCount == 1 { await batch.stop(id) }
        }
        XCTAssertEqual(done?.phase, .stopped)
        XCTAssertEqual(editor.edits.count, 1)
        editor.text += " corrected"
        let undo = await batch.undo(id)
        XCTAssertEqual(undo, .refused)
        XCTAssertTrue(editor.text.hasSuffix(" corrected"))
        XCTAssertEqual(editor.edits.count, 1)
    }

    func testUndoRejectsReplacedOrExtendedTail() async throws {
        for change in ["\n", "\nmanual", " corrected"] {
            let editor = Editor(source + example)
            let batch = try session(editor)
            let pending = await batch.prepare()
            let id = try XCTUnwrap(pending?.id)
            let done = await batch.approve(id)
            XCTAssertEqual(done?.preview.verifiedCount, 2)
            editor.text += change
            let before = editor.text
            let undo = await batch.undo(id)
            XCTAssertNotEqual(undo, .removed)
            XCTAssertEqual(editor.text, before)
            XCTAssertEqual(editor.edits.count, 2)
        }
    }

    func testNoUndoWithoutVerifiedAppend() throws {
        let editor = Editor(source + example)
        let list = try TextEditList(file: url, editor: editor)
        XCTAssertFalse(list.allowsVoiceApproval)
        let before = try list.read()
        XCTAssertThrowsError(try list.replace(row: 2, expected: before, with: ["", "", ""]))
        XCTAssertTrue(editor.edits.isEmpty)
    }

    func testAlternativeMappingAndPartialTyping() async throws {
        let editor = Editor(source)
        let batch = try session(editor)
        for part in ["", "\nR2", "\nR2\tImani\t"] {
            editor.text = source + part
            let run = await batch.observe()
            XCTAssertNil(run)
        }
        editor.text += "Ash"
        let run = await batch.observe()
        XCTAssertEqual(run?.preview.rows.map(\.values), [["R1","Éva","Oak"], ["R3","Noa","Elm"]])
        XCTAssertTrue(editor.edits.isEmpty)
    }

    func testReadbackMustMatchWholeBuffer() async throws {
        let editor = Editor(source + example)
        editor.corrupt = true
        let batch = try session(editor)
        let pending = await batch.prepare()
        let id = try XCTUnwrap(pending?.id)
        let done = await batch.approve(id)
        XCTAssertEqual(done?.phase, .failed(1))
        XCTAssertEqual(done?.preview.verifiedCount, 0)
        let undo = await batch.undo(id)
        XCTAssertEqual(undo, .refused)
        XCTAssertEqual(editor.edits.count, 1)
    }
}

private final class Editor: ListEditor, @unchecked Sendable {
    enum Failure: Error { case changed }
    var text: String
    var focused = true
    var rejectChange = false
    var corrupt = false
    var edits = [(String, String)]()
    init(_ initial: String) { text = initial }
    func read() throws -> String {
        guard focused else { throw Failure.changed }
        return text
    }
    func replaceSuffix(in before: String, removing old: String, with new: String) throws {
        guard focused, !rejectChange, before == text, text.hasSuffix(old) else { throw Failure.changed }
        edits.append((old, new))
        text = String(text.dropLast(old.count)) + new
        if corrupt { text = "!" + text }
    }
}
