import Foundation

/// The only edits the list adapter can request are an append and its exact inverse.
protocol ListEditor: Sendable {
    func read() throws -> String
    func replaceSuffix(in before: String, removing old: String, with new: String) throws
}

private enum ListError: Error { case unsupported, changed, unavailable, unverified }

/// Two tab-separated lists, separated by one empty line. No file I/O. The reader and
/// writer see the same TextEdit buffer, including unsaved edits. Blank output rows
/// exist only in the preview until a person approves.
public final class TextEditList: TableWriter, @unchecked Sendable {
    // All mutable state is protected by editLock. Keep only the exact suffixes
    // this instance appended and verified, never a copy of the user's document.
    private let editLock = NSLock()
    private var verified: [(row: Int, suffix: String)] = []
    private let file: URL
    private let editor: any ListEditor
    public let key: String
    private struct Input: TableReader {
        let list: TextEditList
        func read() throws -> TableState { try list.snapshot().source }
    }
    public var source: any TableReader { Input(list: self) }

    init(file: URL, editor: any ListEditor) throws {
        guard file.isFileURL, file.pathExtension.lowercased() == "txt",
              !file.path.contains(" › ") else { throw ListError.unsupported }
        self.file = file
        self.editor = editor
        self.key = try Snapshot(editor.read(), file: file).source.headers[0]
    }

    private struct Snapshot {
        let text: String
        let source: TableState
        let target: TableState
        let count: Int

        init(_ text: String, file: URL) throws {
            guard text.utf8.count <= 65_536,
                  !text.unicodeScalars.contains(where: {
                      $0 != "\n" && $0 != "\t" && CharacterSet.controlCharacters.contains($0)
                  }) else { throw ListError.unsupported }
            let body = text.hasSuffix("\n") ? String(text.dropLast()) : text
            let blocks = body.components(separatedBy: "\n\n")
            guard blocks.count == 2 else { throw ListError.unsupported }
            func grid(_ block: String) throws -> [[String]] {
                let lines = block.components(separatedBy: "\n")
                guard (1...101).contains(lines.count), !lines.contains("") else { throw ListError.unsupported }
                return lines.map { $0.components(separatedBy: "\t") }
            }
            let input = try grid(blocks[0]), output = try grid(blocks[1])
            let width = output[0].count, capacity = input.count - 1
            guard capacity >= 2, output.count <= input.count,
                  (2...26).contains(input[0].count), (2...input[0].count).contains(width),
                  input.allSatisfy({ $0.count == input[0].count && !$0.contains("") }),
                  !output[0].contains("") else { throw ListError.unsupported }
            self.text = text
            self.source = TableState(documentID: file.path, sheet: "TextEdit", table: "Source",
                                     headers: input[0], rows: Array(input.dropFirst()))
            count = output.count - 1
            var rows = Array(repeating: Array(repeating: "", count: width), count: capacity)
            for (i, row) in output.dropFirst().enumerated() {
                // Growing the last row one field at a time must not erase the baseline.
                guard row.count <= width, row.contains(where: { !$0.isEmpty }),
                      i == count - 1 || (row.count == width && !row.contains("")) else {
                    throw ListError.unsupported
                }
                rows[i].replaceSubrange(0..<row.count, with: row)
            }
            self.target = TableState(documentID: file.path, sheet: "TextEdit", table: "Output",
                                     headers: output[0], rows: rows)
        }

        func suffix(_ row: [String]) -> String {
            let line = row.joined(separator: "\t")
            return text.hasSuffix("\n") ? line + "\n" : "\n" + line
        }
    }

    private func snapshot() throws -> Snapshot { try Snapshot(editor.read(), file: file) }
    public func read() throws -> TableState { try snapshot().target }

    public func replace(row: Int, expected: TableState, with values: [String]) throws {
        _ = try replaceAndRead(row: row, expected: expected, with: values, checking: nil)
    }

    public func replaceAndRead(row: Int, expected: TableState, with values: [String],
                               checking source: (reader: any TableReader, state: TableState)?) throws -> TableState {
        editLock.lock()
        defer { editLock.unlock() }
        let live = try snapshot()
        guard live.target == expected, row >= 2, expected.rows.indices.contains(row - 2),
              values.count == expected.headers.count else { throw ListError.changed }
        let removing: String
        let inserting: String
        if let source {
            guard source.state == live.source, row - 2 == live.count,
                  values.allSatisfy({ !$0.isEmpty && !$0.contains("\t") && !$0.contains("\n") }) else {
                throw ListError.changed
            }
            removing = ""
            inserting = live.suffix(values)
        } else {
            // Undo can only pop the last complete row. Never rewrite a document or skip over a human addition.
            guard values.allSatisfy(\.isEmpty), row - 2 == live.count - 1 else { throw ListError.changed }
            guard let last = verified.last, last.row == row,
                  last.suffix.utf8.elementsEqual(live.suffix(expected.rows[row - 2]).utf8),
                  live.text.utf8.suffix(last.suffix.utf8.count).elementsEqual(last.suffix.utf8) else {
                throw ListError.changed
            }
            removing = last.suffix
            inserting = ""
        }
        let next = String(live.text.dropLast(removing.count)) + inserting
        let candidate = try Snapshot(next, file: file)
        guard candidate.source == live.source,
              candidate.target.verifies(values, at: row - 2, replacing: expected) else { throw ListError.changed }
        try Task.checkCancellation()
        try editor.replaceSuffix(in: live.text, removing: removing, with: inserting)
        let actual = try editor.read()
        guard actual.utf8.elementsEqual(next.utf8) else { throw ListError.unverified }
        if inserting.isEmpty {
            verified.removeLast()
        } else {
            verified.append((row, inserting))
        }
        return candidate.target
    }
}

#if os(macOS)
import AppKit
import ApplicationServices

extension TextEditList {
    public static func isFocused(file: URL) -> Bool {
        (try? TextEditAX(file: file)) != nil
    }

    /// Called only for a file the user selected with --textedit-list.
    public convenience init(focusedFile: URL) throws {
        let path = focusedFile.standardizedFileURL.resolvingSymlinksInPath()
        guard path.isFileURL, path.pathExtension.lowercased() == "txt",
              try path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ListError.unsupported
        }
        try self.init(file: path, editor: TextEditAX(file: path))
    }
}

/// Pin a single focused TextEdit document and its text area. There is deliberately
/// no general-purpose AX writer, keyboard fallback or clipboard operation.
private final class TextEditAX: ListEditor, @unchecked Sendable {
    private let file: URL
    private let area: AXUIElement

    init(file: URL) throws {
        self.file = file
        area = try Self.focusedArea(file: file)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) throws -> CFTypeRef {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success,
              let result else { throw ListError.unavailable }
        return result
    }

    private static func element(_ parent: AXUIElement, _ key: String) throws -> AXUIElement {
        let raw = try attribute(parent, key)
        guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { throw ListError.unsupported }
        return unsafeDowncast(raw, to: AXUIElement.self)
    }

    private static func focusedArea(file: URL) throws -> AXUIElement {
        guard AXIsProcessTrusted() else { throw ListError.unavailable }
        let system = AXUIElementCreateSystemWide()
        let app = try element(system, kAXFocusedApplicationAttribute)
        var pid: pid_t = 0
        guard AXUIElementGetPid(app, &pid) == .success,
              let running = NSRunningApplication(processIdentifier: pid),
              running.bundleIdentifier == "com.apple.TextEdit",
              running.bundleURL?.standardizedFileURL.path == "/System/Applications/TextEdit.app" else {
            throw ListError.unavailable
        }
        let window = try element(app, kAXFocusedWindowAttribute)
        guard let address = try attribute(window, kAXDocumentAttribute) as? String,
              let url = URL(string: address), url.isFileURL,
              url.standardizedFileURL.resolvingSymlinksInPath().path == file.path else {
            throw ListError.changed
        }
        let field = try element(app, kAXFocusedUIElementAttribute)
        var owner: pid_t = 0
        guard AXUIElementGetPid(field, &owner) == .success, owner == pid,
              try CFEqual(element(field, kAXWindowAttribute), window),
              try attribute(field, kAXRoleAttribute) as? String == kAXTextAreaRole,
              try attribute(field, kAXEnabledAttribute) as? Bool == true,
              let size = try attribute(field, kAXNumberOfCharactersAttribute) as? Int,
              (0...65_536).contains(size) else { throw ListError.unsupported }
        // AXSecureTextField is a subrole of AXTextField. Only the document's AXTextArea is eligible.
        for key in [kAXSelectedTextRangeAttribute, kAXSelectedTextAttribute] {
            var settable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(field, key as CFString, &settable) == .success,
                  settable.boolValue else { throw ListError.unsupported }
        }
        return field
    }

    func read() throws -> String {
        guard try CFEqual(Self.focusedArea(file: file), area),
              let text = try Self.attribute(area, kAXValueAttribute) as? String else { throw ListError.changed }
        return text
    }

    func replaceSuffix(in before: String, removing old: String, with new: String) throws {
        guard old.isEmpty != new.isEmpty, before.utf8.suffix(old.utf8.count).elementsEqual(old.utf8),
              try read().utf8.elementsEqual(before.utf8) else { throw ListError.changed }
        let length = old.utf16.count
        var range = CFRange(location: before.utf16.count - length, length: length)
        guard let selection = AXValueCreate(.cfRange, &range),
              AXUIElementSetAttributeValue(area, kAXSelectedTextRangeAttribute as CFString, selection) == .success
        else { throw ListError.unavailable }
        // User input, a document switch or a collapsed selection invalidates the edit.
        guard try read().utf8.elementsEqual(before.utf8) else { throw ListError.changed }
        let selected = try Self.attribute(area, kAXSelectedTextRangeAttribute)
        var actual = CFRange(location: 0, length: 0)
        guard CFGetTypeID(selected) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(selected, to: AXValue.self), .cfRange, &actual),
              actual.location == range.location, actual.length == range.length else { throw ListError.changed }
        try Task.checkCancellation()
        guard AXUIElementSetAttributeValue(area, kAXSelectedTextAttribute as CFString, new as CFString) == .success
        else { throw ListError.unavailable }
    }
}
#endif
