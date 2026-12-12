import Foundation

/// Narrow macOS adapter. Both tables must be on the active sheet of a single, explicitly
/// selected, already open document. No workbook discovery, activation or template matching.
public struct NumbersDocument: TableWriter {
    public var allowsVoiceApproval: Bool { true }
    public enum Failure: Error { case unavailable, changed, invalid, unverified }

    private struct Request: Encodable {
        let path: String
        let sheet: String
        let table: String
        var row: Int?
        var expected: TableState?
        var values: [String]?
        var amounts: [CellAmount?]?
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
        for (row, raw) in verified.numbers ?? [:] {
            guard verified.rows.indices.contains(row), raw.count == verified.headers.count else { throw Failure.invalid }
            for (column, value) in raw.enumerated() where value != nil {
                guard CellAmount(verified.rows[row][column], raw: value) != nil else { throw Failure.invalid }
            }
        }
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
        request.amounts = values.map { CellAmount($0) }
        guard try checked(request).verifies(values, at: row - 2, replacing: expected)
        else { throw Failure.unverified }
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
            const format = header ? 'text' : cell.format()
            check(format === undefined || ['text', 'automatic', 'number', 'currency'].includes(format))
            const v = cell.value()
            if (v == null || typeof v === 'string') return {text: v || '', raw: null, format}
            check(!header && format !== 'text' && typeof v === 'number' && Number.isFinite(v))
            const text = cell.formattedValue()
            check(typeof text === 'string' && text.length > 0)
            return {text, raw: v, format}
        }
        function read() {
            const table = locate()
            const height = table.rowCount(), width = table.columnCount()
            check(width >= 2 && width <= 26 && height >= 2 && height * width <= 512)
            const rows = [], numbers = {}
            for (let r = 0; r < height; ++r) {
                const cells = []
                for (let c = 0; c < width; ++c) cells.push(value(table.rows[r].cells[c], r === 0))
                rows.push(cells.map(x => x.text))
                if (cells.some(x => x.raw !== null)) numbers[r - 1] = cells.map(x => x.raw)
            }
            const headers = rows.shift()
            return {documentID: request.path, sheet: request.sheet, table: request.table, headers, rows,
                    numbers: Object.keys(numbers).length ? numbers : undefined}
        }
        const snapshot = read()
        if (!request.expected) return JSON.stringify(snapshot)
        const old = request.expected
        check(JSON.stringify(snapshot.headers) === JSON.stringify(old.headers))
        check(JSON.stringify(snapshot.rows) === JSON.stringify(old.rows))
        check(JSON.stringify(snapshot.numbers) === JSON.stringify(old.numbers))
        const i = request.row - 2
        const amounts = old.numbers && old.numbers[i]
        function replacement(j, current) {
            check(current.text === old.rows[i][j] && current.raw === (amounts ? amounts[j] : null))
            if (request.values[j] === '') return ''
            const amount = request.amounts && request.amounts[j]
            if (current.format === 'number') {
                check(amount && !amount.unit)
                return amount.value
            }
            // Send the whole amount, including the unit. A bare number would
            // silently inherit whatever currency the destination uses.
            if (current.format === 'currency') check(amount && amount.unit)
            return request.values[j]
        }
        const target = locate().rows[i + 1]
        // Check all destination formats before changing the first cell.
        request.values.forEach((_, j) => replacement(j, value(target.cells[j], false)))
        for (let j = 0; j < request.values.length; ++j) {
            const cell = locate().rows[i + 1].cells[j]
            cell.value = replacement(j, value(cell, false))
        }
        return JSON.stringify(read())
    }
    """#
}
