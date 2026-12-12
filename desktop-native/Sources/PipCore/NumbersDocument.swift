import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Numbers has two bundle IDs: up to version 14 it is `com.apple.iWork.Numbers`, newer ones are
/// `com.apple.Numbers`. Everything that talks to Numbers asks here.
public enum NumbersApp {
    public static let ids = ["com.apple.Numbers", "com.apple.iWork.Numbers"]

    /// The Numbers in front, else a running one, else the installed one.
    public static var id: String {
        #if canImport(AppKit)
        let workspace = NSWorkspace.shared
        return pick(front: workspace.frontmostApplication?.bundleIdentifier,
                    isRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty },
                    isInstalled: { workspace.urlForApplication(withBundleIdentifier: $0) != nil })
        #else
        return ids[0]
        #endif
    }

    static func pick(front: String?, isRunning: (String) -> Bool, isInstalled: (String) -> Bool) -> String {
        if let front, ids.contains(front) { return front }
        return ids.first(where: isRunning) ?? ids.first(where: isInstalled) ?? ids[0]
    }

    /// The scripts are written for `ids[0]`; this names the Numbers on this Mac.
    public static func script(_ text: String) -> String {
        text.replacingOccurrences(of: "Application('\(ids[0])')", with: "Application('\(id)')")
    }
}

/// Narrow macOS adapter. Both tables must be on the active sheet of a single, explicitly
/// selected, already open document. No workbook discovery, activation or template matching.
public struct NumbersDocument: TableWriter {
    public var allowsVoiceApproval: Bool { true }
    public var canAppendRows: Bool { true }
    public enum Failure: Error { case unavailable, changed, invalid, unverified }

    private enum ReadFailure: String, Error {
        case locked, header, dimensions, formula, format, value, numeric, changed, bridge
    }

    /// The watcher may log only these fixed codes. No filenames, cell contents or event errors.
    public static func diagnostic(_ error: Error) -> String {
        if let failure = error as? ReadFailure { return failure.rawValue }
        if error is TableFocusLoss { return "focus" }
        if error is DecodingError { return "decode" }
        if let failure = error as? Failure {
            switch failure {
            case .unavailable: return "unavailable"
            case .changed: return "changed"
            case .invalid: return "invalid"
            case .unverified: return "unverified"
            }
        }
        return "bridge"
    }

    private struct Request: Encodable {
        let path: String
        let sheet: String
        let table: String
        var row: Int?
        var source: TableState?
        var expected: TableState?
        var values: [String]?
        var amounts: [CellAmount?]?
        var append: Bool?
        var remove: Bool?
        var resume: Int?
    }

    private let location: Request
    private let frontmost: @Sendable () -> Bool
    private let call: @Sendable (Data) throws -> Data

    public init(file: URL, sheet: String, table: String) throws {
        try self.init(file: file, sheet: sheet, table: table, frontmost: {
            #if canImport(AppKit)
            return NumbersApp.ids.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
            #else
            return true
            #endif
        }, call: { try Self.automate($0) })
    }

    init(file: URL, sheet: String, table: String, frontmost: @escaping @Sendable () -> Bool = { true },
         call: @escaping @Sendable (Data) throws -> Data) throws {
        guard file.isFileURL, file.pathExtension == "numbers", !sheet.isEmpty, !table.isEmpty else {
            throw Failure.invalid
        }
        location = Request(path: file.standardizedFileURL.path, sheet: sheet, table: table)
        self.call = call
        self.frontmost = frontmost
    }

    private func checked(_ request: Request) throws -> TableState {
        guard frontmost() else { throw TableFocusLoss.beforeWrite }
        do {
            let state = try decoded(request)
            guard frontmost() else {
                throw request.expected == nil ? TableFocusLoss.beforeWrite : TableFocusLoss.afterWrite
            }
            return state
        } catch let focus as TableFocusLoss {
            throw focus
        } catch {
            // A failed Apple Event can race the app switch and lose its JSON response.
            // A submitted operation is then eligible for read-back only, never another write.
            guard frontmost() else {
                throw request.expected == nil ? TableFocusLoss.beforeWrite : TableFocusLoss.afterWrite
            }
            throw error
        }
    }

    private func decoded(_ request: Request) throws -> TableState {
        let response = try call(JSONEncoder().encode(request))
        if let status = try? JSONDecoder().decode(String.self, from: response) {
            if let reason = ReadFailure(rawValue: status) { throw reason }
            if status == "notFront" { throw TableFocusLoss.beforeWrite }
            if status == "awaitReadback", request.expected != nil { throw TableFocusLoss.afterWrite }
            if status.hasPrefix("partial:"), let count = Int(status.dropFirst(8)),
               let values = request.values, count >= (request.resume ?? 0), count < values.count,
               count > 0 || request.append == true || request.resume == 0 {
                throw TableFocusLoss.partial(count)
            }
            throw Failure.invalid
        }
        let verified = try JSONDecoder().decode(TableState.self, from: response)
        guard verified.documentID == location.path, verified.sheet == location.sheet, verified.table == location.table,
              (2...26).contains(verified.headers.count), verified.rows.allSatisfy({ $0.count == verified.headers.count })
        else { throw Failure.changed }
        for (row, raw) in verified.numbers ?? [:] {
            guard verified.rows.indices.contains(row), raw.count == verified.headers.count else { throw Failure.invalid }
            for (column, value) in raw.enumerated() where value != nil {
                guard CellAmount(verified.rows[row][column], raw: value) != nil else { throw ReadFailure.numeric }
            }
        }
        return verified
    }

    public func read() throws -> TableState { try checked(location) }

    public func replace(row: Int, expected: TableState, with values: [String]) throws {
        _ = try replaceAndRead(row: row, expected: expected, with: values, checking: nil)
    }

    public func replaceAndRead(row: Int, expected: TableState, with values: [String],
                               checking source: (reader: any TableReader, state: TableState)?) throws -> TableState {
        try write(row: row, expected: expected, with: values, checking: source, resume: nil)
    }

    public func resumeAndRead(row: Int, expected: TableState, with values: [String],
                              checking source: (reader: any TableReader, state: TableState),
                              after columns: Int) throws -> TableState {
        try write(row: row, expected: expected, with: values, checking: source, resume: columns)
    }

    private func write(row: Int, expected: TableState, with values: [String],
                       checking source: (reader: any TableReader, state: TableState)?,
                       resume: Int?) throws -> TableState {
        guard row >= 2, row - 2 <= expected.rows.count, expected.documentID == location.path,
              expected.sheet == location.sheet, expected.table == location.table,
              values.count == expected.headers.count, !values.isEmpty else { throw Failure.invalid }
        let blank = Array(repeating: "", count: values.count)
        let append = row - 2 == expected.rows.count
        if append {
            guard source != nil, row <= 512 / values.count else { throw Failure.invalid }
        }
        let before = append ? blank : expected.rows[row - 2]
        guard before.count == values.count,
              (values == blank && before.allSatisfy({ !$0.isEmpty }) && resume == nil) ||
              (before == blank && values.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("=") })) else {
            throw Failure.invalid
        }
        var request = location
        if let columns = resume {
            guard values.indices.contains(columns), columns > 0 || append else { throw Failure.invalid }
            let partial = try read()
            let prefix = Array(values.prefix(columns)) + blank.dropFirst(columns)
            guard partial.verifies(Array(prefix), at: row - 2, replacing: expected) else { throw Failure.changed }
            request.expected = partial
            request.resume = columns
        } else {
            request.expected = expected
            if append { request.append = true }
        }
        if let source {
            if let other = source.reader as? NumbersDocument {
                guard other.location.path == location.path, other.location.sheet == location.sheet,
                      other.location.table == source.state.table, other.location.table != location.table,
                      source.state.documentID == location.path, source.state.sheet == location.sheet
                else { throw Failure.changed }
                request.source = source.state
            } else {
                guard try source.reader.read() == source.state else { throw Failure.changed }
            }
            try Task.checkCancellation()
        }
        request.row = row
        request.values = values
        request.amounts = values.map { CellAmount($0) }
        let live = try checked(request)
        guard frontmost() else { throw TableFocusLoss.afterWrite }
        guard live.verifies(values, at: row - 2, replacing: expected) else {
            if !frontmost() { throw TableFocusLoss.afterWrite }
            throw Failure.unverified
        }
        return live
    }

    /// Undo may remove only the last verified physical row from the exact live snapshot.
    public func removeLastRow(expected: TableState) throws -> TableState {
        guard expected.documentID == location.path, expected.sheet == location.sheet,
              expected.table == location.table, expected.rows.count > 1,
              let last = expected.rows.last, last.count == expected.headers.count,
              last.allSatisfy({ !$0.isEmpty }) else { throw Failure.invalid }
        var request = location
        request.expected = expected
        request.remove = true
        var restored = expected
        restored.rows.removeLast()
        restored.numbers?[restored.rows.count] = nil
        if restored.numbers?.isEmpty == true { restored.numbers = nil }
        guard try checked(request) == restored else { throw Failure.unverified }
        return restored
    }

    // Only the static script is passed on the command line. All cell data is JSON on stdin.
    private static func automate(_ payload: Data) throws -> Data {
        #if os(macOS)
        guard payload.count <= 512_000 else { throw Failure.invalid }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", NumbersApp.script(script)]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        defer { timeout.cancel() }
        do {
            try input.fileHandleForWriting.write(contentsOf: payload)
            try input.fileHandleForWriting.close()
            let data = try output.fileHandleForReading.readToEnd()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let data, !data.isEmpty else { throw Failure.unavailable }
            return data
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        #else
        throw Failure.unavailable
        #endif
    }

    static let script = #"""
    function run() {
        ObjC.import('Foundation')
        ObjC.import('AppKit')
        const input = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile
        const request = JSON.parse(ObjC.unwrap($.NSString.alloc.initWithDataEncoding(input, $.NSUTF8StringEncoding)))
        const app = Application('com.apple.Numbers')
        function check(ok, reason = 'changed') {
            if (!ok) {
                const failure = Error('Cannot verify the selected table')
                failure.codeName = reason
                throw failure
            }
        }
        function focused() {
            check(app.running())
            const front = ObjC.unwrap($.NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier)
            if (!['com.apple.Numbers', 'com.apple.iWork.Numbers'].includes(front) ||
                !app.frontmost() || !app.documents.length) return false
            const doc = app.documents[0]
            const file = doc.file()
            return file && file.toString() === request.path && doc.activeSheet().name() === request.sheet
        }
        function locate(name = request.table) {
            // Never redirect an in-flight row if the selected document or sheet changes.
            check(app.running())
            const doc = app.documents[0]
            check(doc.file().toString() === request.path)
            const sheet = doc.activeSheet()
            check(sheet.name() === request.sheet)
            const table = sheet.tables.byName(name)
            check(table.name() === name)
            check(!table.locked(), 'locked')
            check(table.headerRowCount() === 1 && table.footerRowCount() === 0, 'header')
            return table
        }
        function decoded(v, format, formula, text, header) {
            check(formula === null || formula === undefined || formula === '', 'formula')
            check(format === undefined || ['text', 'automatic', 'number', 'currency'].includes(format), 'format')
            if (header) format = 'text'
            if (v == null || typeof v === 'string') return {text: v || '', raw: null, format}
            check(!header && format !== 'text' && typeof v === 'number' && Number.isFinite(v), 'value')
            check(typeof text === 'string' && text.length > 0, 'numeric')
            return {text, raw: v, format}
        }
        function value(cell, header) {
            const v = cell.value()
            return decoded(v, cell.format(), cell.formula(),
                           typeof v === 'number' ? cell.formattedValue() : null, header)
        }
        // Ask Numbers for one column per property. Some versions omit empty
        // entries, so use individual cells if the arrays cannot be aligned.
        function column(table, c, height) {
            let values, formats, formulas, displays
            try {
                const cells = table.columns[c].cells
                values = cells.value()
                formats = cells.format()
                formulas = cells.formula()
                if (![values, formats, formulas].every(a => Array.isArray(a) && a.length === height)) return null
                if (values.some(v => typeof v === 'number')) {
                    displays = cells.formattedValue()
                    if (!Array.isArray(displays) || displays.length !== height) return null
                }
            } catch (_) { return null }
            // Validation errors must stop the request, never retry a different way.
            return values.map((v, r) => decoded(v, formats[r], formulas[r], displays && displays[r], r === 0))
        }
        function read(name = request.table) {
            const table = locate(name)
            const height = table.rowCount(), width = table.columnCount()
            check(width >= 2 && width <= 26 && height >= 2 && height * width <= 512, 'dimensions')
            const columns = []
            for (let c = 0; c < width; ++c) columns.push(column(table, c, height))
            const rows = [], numbers = {}
            for (let r = 0; r < height; ++r) {
                const cells = columns.map((col, c) => col ? col[r] : value(table.rows[r].cells[c], r === 0))
                rows.push(cells.map(x => x.text))
                if (cells.some(x => x.raw !== null)) numbers[r - 1] = cells.map(x => x.raw)
            }
            // Project only a contiguous, genuinely empty right edge after validating every
            // physical cell. A formula, whitespace, zero or unsupported format is not empty.
            // Source checks, preflight, read-back and Undo all use this same projection.
            const headers = rows.shift()
            let used = width
            while (used > 0 && headers[used - 1] === '' && rows.every(row => row[used - 1] === '')) --used
            headers.length = used
            check(used >= 2 && headers.every(name => name.trim().length > 0), 'header')
            if (used < width) {
                rows.forEach(row => { row.length = used })
                Object.keys(numbers).forEach(key => { numbers[key].length = used })
            }
            return {documentID: request.path, sheet: request.sheet, table: name, headers, rows,
                    numbers: Object.keys(numbers).length ? numbers : undefined}
        }
        function unchanged(old) {
            check(old.documentID === request.path && old.sheet === request.sheet)
            const snapshot = read(old.table)
            check(JSON.stringify(snapshot.headers) === JSON.stringify(old.headers))
            check(JSON.stringify(snapshot.rows) === JSON.stringify(old.rows))
            check(JSON.stringify(snapshot.numbers) === JSON.stringify(old.numbers))
        }
        let completed = request.resume || 0, inserted = false, assigning = false, removing = false
        function interrupted() {
            if (assigning || removing || (request.values && completed === request.values.length)) return 'awaitReadback'
            return inserted || completed > 0 ? 'partial:' + completed : 'notFront'
        }
        try {
            if (!focused()) return JSON.stringify('notFront')
            if (!request.expected) {
                const state = read()
                return JSON.stringify(focused() ? state : 'notFront')
            }
            if (request.source) {
                check(request.source.table !== request.table)
                unchanged(request.source)
            }
            const old = request.expected
            check(old.table === request.table)
            unchanged(old)
            if (request.remove) {
                const table = locate()
                check(old.rows.length > 1 && table.rowCount() === old.rows.length + 1)
                if (!focused()) return JSON.stringify('notFront')
                removing = true
                table.rowCount = old.rows.length
                check(locate().rowCount() === old.rows.length)
            } else {
                const i = request.row - 2
                if (request.append) {
                    const table = locate()
                    check(i === old.rows.length && table.rowCount() === i + 1 &&
                          (i + 2) * table.columnCount() <= 512, 'dimensions')
                    if (!focused()) return JSON.stringify('notFront')
                    assigning = true
                    table.rowCount = i + 2
                    assigning = false
                    inserted = true
                    old.rows.push(request.values.map(() => ''))
                    unchanged(old)
                }
                const amounts = old.numbers && old.numbers[i]
                function replacement(j, current) {
                    check(current.text === old.rows[i][j] && current.raw === (amounts ? amounts[j] : null))
                    if (request.values[j] === '') return ''
                    const amount = request.amounts && request.amounts[j]
                    if (current.format === 'number') {
                        check(amount && !amount.unit)
                        return amount.value
                    }
                    if (current.format === 'currency') check(amount && amount.unit)
                    return request.values[j]
                }
                const target = locate().rows[i + 1]
                try {
                    const last = String.fromCharCode(64 + request.values.length)
                    const here = locate()
                    here.selectionRange = here.ranges[`A${i + 2}:${last}${i + 2}`]
                } catch (_) {}
                for (let j = completed; j < request.values.length; ++j) {
                    replacement(j, value(target.cells[j], false))
                }
                // Acknowledged prefixes can resume only after the adapter proves ownership.
                // An Apple Event with an uncertain result is never reissued.
                for (let j = completed; j < request.values.length; ++j) {
                    const cell = locate().rows[i + 1].cells[j]
                    const next = replacement(j, value(cell, false))
                    if (!focused()) return JSON.stringify(interrupted())
                    assigning = true
                    cell.value = next
                    assigning = false
                    completed = j + 1
                }
            }
            if (!focused()) return JSON.stringify('awaitReadback')
            const state = read()
            return JSON.stringify(focused() ? state : 'awaitReadback')
        } catch (error) {
            if (interrupted() === 'awaitReadback') return JSON.stringify('awaitReadback')
            if (!focused()) return JSON.stringify(interrupted())
            const reasons = ['locked', 'header', 'dimensions', 'formula', 'format', 'value', 'numeric', 'changed']
            return JSON.stringify(reasons.includes(error.codeName) ? error.codeName : 'bridge')
        }
    }
    """#
}
