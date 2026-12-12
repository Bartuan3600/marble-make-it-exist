import Foundation

/// Narrow macOS adapter. Both tables must be on the active sheet of a single, explicitly
/// selected, already open document. No workbook discovery, activation or template matching.
public struct NumbersDocument: TableWriter {
    public enum Failure: Error { case unavailable, changed, invalid, unverified }

    private struct Request: Encodable {
        let path: String
        let sheet: String
        let table: String
        var row: Int?
        var expected: TableState?
        var values: [String]?
    }

    private let location: Request
    private let call: @Sendable (Data) throws -> Data

    public init(file: URL, sheet: String, table: String) throws {
        try self.init(file: file, sheet: sheet, table: table, call: { try Self.automate($0) })
    }

    init(file: URL, sheet: String, table: String, call: @escaping @Sendable (Data) throws -> Data) throws {
        guard file.isFileURL, file.pathExtension == "numbers", !sheet.isEmpty, !table.isEmpty else {
            throw Failure.invalid
        }
        location = Request(path: file.standardizedFileURL.path, sheet: sheet, table: table)
        self.call = call
    }

    private func checked(_ request: Request) throws -> TableState {
        let response = try call(JSONEncoder().encode(request))
        let verified = try JSONDecoder().decode(TableState.self, from: response)
        guard verified.documentID == location.path, verified.sheet == location.sheet, verified.table == location.table,
              (2...26).contains(verified.headers.count), verified.rows.allSatisfy({ $0.count == verified.headers.count })
        else { throw Failure.changed }
        return verified
    }

    public func read() throws -> TableState { try checked(location) }

    public func replace(row: Int, expected: TableState, with values: [String]) throws {
        guard row >= 2, expected.rows.indices.contains(row - 2), expected.documentID == location.path,
              expected.sheet == location.sheet, expected.table == location.table, values.count == expected.headers.count,
              expected.rows[row - 2].count == values.count, !values.isEmpty else { throw Failure.invalid }
        let blank = Array(repeating: "", count: values.count)
        let before = expected.rows[row - 2]
        guard (values == blank && before.allSatisfy({ !$0.isEmpty })) ||
              (before == blank && values.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("=") })) else {
            throw Failure.invalid
        }
        var request = location
        request.row = row
        request.expected = expected
        request.values = values
        var after = expected
        after.rows[row - 2] = values
        guard try checked(request) == after else { throw Failure.unverified }
    }

    // Only the static script is passed on the command line. All cell data is JSON on stdin.
    private static func automate(_ payload: Data) throws -> Data {
        #if os(macOS)
        guard payload.count <= 512_000 else { throw Failure.invalid }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script]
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
        const input = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile
        const request = JSON.parse(ObjC.unwrap($.NSString.alloc.initWithDataEncoding(input, $.NSUTF8StringEncoding)))
        const app = Application('com.apple.Numbers')
        function check(ok) { if (!ok) throw Error('Cannot verify the selected table') }
        function locate() {
            check(app.running() && app.frontmost())
            const doc = app.documents[0]
            check(doc.file().toString() === request.path)
            const sheet = doc.activeSheet()
            check(sheet.name() === request.sheet)
            const table = sheet.tables.byName(request.table)
            check(table.name() === request.table && !table.locked())
            check(table.headerRowCount() === 1 && table.footerRowCount() === 0)
            return table
        }
        function value(cell, header) {
            const formula = cell.formula()
            check(formula === null || formula === undefined || formula === '')
            if (!header) { const f = cell.format(); check(f === 'text' || f === undefined) }
            const v = cell.value()
            check(v == null || typeof v === 'string')
            return v == null ? '' : v
        }
        function read() {
            const table = locate()
            const height = table.rowCount(), width = table.columnCount()
            check(width >= 2 && width <= 26 && height >= 2 && height * width <= 512)
            const rows = []
            for (let r = 0; r < height; ++r) {
                const row = []
                for (let c = 0; c < width; ++c) row.push(value(table.rows[r].cells[c], r === 0))
                rows.push(row)
            }
            const headers = rows.shift()
            return {documentID: request.path, sheet: request.sheet, table: request.table, headers, rows}
        }
        const snapshot = read()
        if (!request.expected) return JSON.stringify(snapshot)
        const old = request.expected
        check(JSON.stringify(snapshot.headers) === JSON.stringify(old.headers))
        check(JSON.stringify(snapshot.rows) === JSON.stringify(old.rows))
        const i = request.row - 2
        for (let j = 0; j < request.values.length; ++j) {
            const cell = locate().rows[i + 1].cells[j]
            check(value(cell, false) === old.rows[i][j])
            cell.value = request.values[j]
        }
        return JSON.stringify(read())
    }
    """#
}
