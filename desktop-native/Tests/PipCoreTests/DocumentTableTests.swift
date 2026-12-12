import AppKit
import CoreText
import XCTest
@testable import PipCore

/// Saved files as tables (#150): CSV/TSV, TXT, Markdown, RTF, XLSX, DOCX, and PDF as a read-only source.
/// Every file here is made up. Each destination goes through the real engine: review, approve,
/// read-back after every row, and Undo that leaves the file as it was.
final class DocumentTableTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pip-docs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    // MARK: Fixtures

    private let invoicesCSV = """
        Invoice,Customer,Amount,Due
        INV-101,Birch & Co,€120.00,2026-12-20
        INV-102,Cobalt Bakery,€85.50,2026-12-21
        INV-103,"Dune Studio, Ltd",€240.00,2026-12-22
        INV-104,Elm Repairs,€60.00,2026-12-23

        """
    private let expected = [["Birch & Co", "INV-101", "€120.00"], ["Cobalt Bakery", "INV-102", "€85.50"],
                            ["Dune Studio, Ltd", "INV-103", "€240.00"], ["Elm Repairs", "INV-104", "€60.00"]]

    @discardableResult
    private func file(_ name: String, _ text: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Zip files with the system's /usr/bin/zip, as an Office file is a ZIP archive.
    private func zip(_ name: String, _ parts: [String: String]) throws -> URL {
        let work = dir.appendingPathComponent("parts-\(UUID().uuidString)")
        for (path, text) in parts {
            let url = work.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let out = dir.appendingPathComponent(name)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = work
        p.arguments = ["-X", "-q", "-r", out.path, "[Content_Types].xml"] + parts.keys.filter { $0 != "[Content_Types].xml" }.sorted()
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return out
    }

    private func entries(_ url: URL) throws -> [String: [UInt8]] {
        let z = try ZipArchive(Data(contentsOf: url))
        return try Dictionary(uniqueKeysWithValues: z.names.map { ($0, try z.read($0)) })
    }

    private func pdf(_ name: String, _ lines: [String]) throws -> URL {
        let url = dir.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        for (i, line) in lines.enumerated() {
            let text = NSAttributedString(string: line, attributes: [.font: NSFont(name: "Helvetica", size: 14)!])
            ctx.textPosition = CGPoint(x: 72, y: 720 - CGFloat(i) * 28)
            CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    // MARK: Engine

    /// Review, approve, check the file, Undo. Returns the file's text after approval.
    @discardableResult
    private func fill(_ source: any TableReader, _ table: FileTable, rows: Int = 3,
                      check: (TableState) throws -> Void = { _ in }) async throws -> TableUndo {
        let key = try XCTUnwrap(DocumentFiles.key(of: source.read()))
        let batch = TableBatch(table: table, source: source, key: key, today: { "2026-12-12" })
        let review = await batch.prepare()
        let run = try XCTUnwrap(review, "no offer for \(table.url.lastPathComponent)")
        XCTAssertEqual(run.preview.rows.count, rows)
        let done = await batch.approve(run.id)
        XCTAssertEqual(done?.phase, .done, table.url.lastPathComponent)
        XCTAssertEqual(done?.preview.verifiedCount, rows)
        try check(table.read())
        return await batch.undo(run.id)
    }

    private func filled(_ state: TableState, _ count: Int = 4) -> [[String]] {
        Array(state.rows.prefix(count))
    }

    // MARK: Text formats

    func testCSVFillsAndUndoRestoresEveryByte() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let log = try file("log.csv", "Customer,Invoice,Amount\r\nBirch & Co,INV-101,€120.00\r\n")
        let before = try Data(contentsOf: log)
        let table = try DocumentFiles.tables(at: log)[0]
        let undo = try await fill(source, table) { state in
            XCTAssertEqual(self.filled(state), self.expected)
        }
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertEqual(undo, .removed, text)
        XCTAssertEqual(try Data(contentsOf: log), before)
    }

    func testCSVQuotesAWrittenComma() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let log = try file("log.csv", "Customer,Invoice,Amount\nBirch & Co,INV-101,€120.00")
        let table = try DocumentFiles.tables(at: log)[0]
        let key = try XCTUnwrap(DocumentFiles.key(of: source.read()))
        let batch = TableBatch(table: table, source: source, key: key, today: { "2026-12-12" })
        let pending = await batch.prepare()
        let run = try XCTUnwrap(pending)
        _ = await batch.approve(run.id)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), """
            Customer,Invoice,Amount
            Birch & Co,INV-101,€120.00
            Cobalt Bakery,INV-102,€85.50
            "Dune Studio, Ltd",INV-103,€240.00
            Elm Repairs,INV-104,€60.00
            """)
        let undone = await batch.undo(run.id)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "Customer,Invoice,Amount\nBirch & Co,INV-101,€120.00")
    }

    func testSemicolonCSVAndTSV() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.tsv", invoicesCSV
            .replacingOccurrences(of: "\"Dune Studio, Ltd\"", with: "Dune Studio, Ltd")
            .replacingOccurrences(of: ",", with: "\t").replacingOccurrences(of: "Dune Studio\t Ltd", with: "Dune Studio, Ltd")),
                                              writable: false)[0]
        XCTAssertEqual(try source.read().rows[2][1], "Dune Studio, Ltd")
        let log = try file("log.csv", "Customer;Invoice;Amount\nBirch & Co;INV-101;€120.00\n;;\n")
        let before = try Data(contentsOf: log)
        let undo = try await fill(source, try DocumentFiles.tables(at: log)[0]) { state in
            XCTAssertEqual(self.filled(state), self.expected)
        }
        XCTAssertTrue(try String(contentsOf: log, encoding: .utf8).isEmpty == false)
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try Data(contentsOf: log), before, "the existing empty row ;; comes back as it was")
    }

    func testTextFileWithTwoTabBlocksAndProse() async throws {
        let url = try file("Desk notes.txt", """
            Week 50 notes.

            Invoice\tCustomer\tAmount
            INV-101\tBirch & Co\t€120.00
            INV-102\tCobalt Bakery\t€85.50
            INV-103\tDune Studio, Ltd\t€240.00
            INV-104\tElm Repairs\t€60.00

            Customer\tInvoice\tAmount
            Birch & Co\tINV-101\t€120.00

            Call Elm back on Friday.
            """)
        let before = try Data(contentsOf: url)
        let tables = try DocumentFiles.tables(at: url)
        XCTAssertEqual(tables.map(\.table), ["Table 1", "Table 2"])
        let source = try DocumentFiles.tables(at: url, writable: false)[0]
        let undo = try await fill(source, tables[1]) { state in
            XCTAssertEqual(self.filled(state), self.expected)
        }
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testMarkdownPipeTable() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let url = try file("log.md", """
            # Payment log

            | Customer | Invoice | Amount |
            |----------|:-------:|-------:|
            | Birch & Co | INV-101 | €120.00 |

            Updated weekly.

            """)
        let before = try Data(contentsOf: url)
        let undo = try await fill(source, try DocumentFiles.tables(at: url)[0]) { _ in
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(text.contains("| Birch & Co | INV-101 | €120.00 |\n| Cobalt Bakery | INV-102 | €85.50 |\n"), text)
            XCTAssertTrue(text.hasSuffix("| Elm Repairs | INV-104 | €60.00 |\n\nUpdated weekly.\n"), text)
        }
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testRTFKeepsTheTextStyleAndUndoesTheText() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let body = NSMutableAttributedString(string: "Payment log\n", attributes: [.font: NSFont(name: "Helvetica-Bold", size: 16)!])
        body.append(NSAttributedString(string: "Customer\tInvoice\tAmount\nBirch & Co\tINV-101\t€120.00\n",
                                       attributes: [.font: NSFont(name: "Menlo", size: 12)!]))
        let url = dir.appendingPathComponent("log.rtf")
        try body.rtf(from: NSRange(location: 0, length: body.length), documentAttributes: [:])!.write(to: url)
        let undo = try await fill(source, try DocumentFiles.tables(at: url)[0]) { state in
            XCTAssertEqual(self.filled(state), self.expected)
            let saved = try XCTUnwrap(NSAttributedString(rtf: Data(contentsOf: url), documentAttributes: nil))
            let at = (saved.string as NSString).range(of: "Elm Repairs").location
            let font = saved.attribute(.font, at: at, effectiveRange: nil) as? NSFont
            XCTAssertEqual(font?.fontName, "Menlo-Regular")
        }
        XCTAssertEqual(undo, .removed)
        let saved = try XCTUnwrap(NSAttributedString(rtf: Data(contentsOf: url), documentAttributes: nil))
        XCTAssertEqual(saved.string, body.string)
    }

    // MARK: Excel

    private func workbook(_ name: String, log: String, logRows: String = "") throws -> URL {
        let row = { (n: Int, inv: Int, cust: Int, amount: String, due: Int) in
            "<row r=\"\(n)\" spans=\"1:4\"><c r=\"A\(n)\" t=\"s\"><v>\(inv)</v></c><c r=\"B\(n)\" t=\"s\"><v>\(cust)</v></c><c r=\"C\(n)\" s=\"1\"><v>\(amount)</v></c><c r=\"D\(n)\" s=\"2\"><v>\(due)</v></c></row>"
        }
        let ns = #"xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships""#
        return try zip(name, [
            "[Content_Types].xml": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>"#,
            "_rels/.rels": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>"#,
            "xl/workbook.xml": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook "# + ns + #"><sheets><sheet name="Invoices" sheetId="1" r:id="rId1"/><sheet name="Log" sheetId="2" r:id="rId2"/></sheets></workbook>"#,
            "xl/_rels/workbook.xml.rels": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="/xl/worksheets/sheet2.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/><Relationship Id="rId4" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>"#,
            "xl/sharedStrings.xml": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="14" uniqueCount="14"><si><t>Invoice</t></si><si><t>Customer</t></si><si><t>Amount</t></si><si><t>Due</t></si><si><t>INV-101</t></si><si><t>INV-102</t></si><si><t>INV-103</t></si><si><t>INV-104</t></si><si><t>Birch &amp; Co</t></si><si><t>Cobalt Bakery</t></si><si><r><t>Dune Studio</t></r><r><rPr><b/></rPr><t xml:space="preserve">, Ltd</t></r></si><si><t>Elm Repairs</t></si><si><t>Paid</t></si><si><t>Note</t></si></sst>"#,
            "xl/styles.xml": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts count="1"><numFmt numFmtId="164" formatCode="[$€-2]\ #,##0.00"/></numFmts><cellXfs count="3"><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="14"/></cellXfs></styleSheet>"#,
            "xl/worksheets/sheet1.xml": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet "# + ns + #"><dimension ref="A1:D5"/><sheetData><row r="1" spans="1:4"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c><c r="D1" t="s"><v>3</v></c></row>"#
                + row(2, 4, 8, "120", 46376) + row(3, 5, 9, "85.5", 46377) + row(4, 6, 10, "240", 46378) + row(5, 7, 11, "60", 46379)
                + "</sheetData></worksheet>",
            "xl/worksheets/sheet2.xml": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet "# + ns + #"><sheetData>"# + log + logRows + "</sheetData><pageMargins left=\"0.7\" right=\"0.7\" top=\"0.75\" bottom=\"0.75\" header=\"0.3\" footer=\"0.3\"/></worksheet>",
        ])
    }

    private let logHeader = #"<row r="1"><c r="A1" t="s"><v>1</v></c><c r="B1" t="s"><v>0</v></c><c r="C1" t="s"><v>2</v></c><c r="D1" t="s"><v>3</v></c><c r="F1" t="s"><v>13</v></c></row><row r="2"><c r="A2" t="s"><v>8</v></c><c r="B2" t="s"><v>4</v></c><c r="C2" s="1"><v>120</v></c><c r="D2" s="2"><v>46376</v></c><c r="F2" t="inlineStr"><is><t>keep me</t></is></c></row>"#

    func testExcelSheetsReadSharedStringsNumbersAndDates() throws {
        let tables = try DocumentFiles.tables(at: workbook("book.xlsx", log: logHeader))
        XCTAssertEqual(tables.map(\.table), ["Invoices", "Log"])
        let invoices = try tables[0].read()
        XCTAssertEqual(invoices.headers, ["Invoice", "Customer", "Amount", "Due"])
        XCTAssertEqual(invoices.rows[2], ["INV-103", "Dune Studio, Ltd", "240", "2026-12-22"])
        let log = try tables[1].read()
        XCTAssertEqual(log.headers, ["Customer", "Invoice", "Amount", "Due"], "a gap ends the header row")
        XCTAssertEqual(log.rows.count, 21, "one row plus twenty empty slots")
    }

    func testExcelFillWritesNumbersAndTextKeepsStylesAndUndoes() async throws {
        let url = try workbook("book.xlsx", log: logHeader,
                               logRows: #"<row r="3" ht="20" customHeight="1"><c r="A3" s="0"/><c r="C3" s="1"/><c r="D3" s="2"/></row>"#)
        let before = try entries(url)
        let tables = try DocumentFiles.tables(at: url)
        let source = try DocumentFiles.tables(at: url, writable: false)[0]
        let undo = try await fill(source, tables[1]) { state in
            XCTAssertEqual(self.filled(state), [
                ["Birch & Co", "INV-101", "120", "2026-12-20"], ["Cobalt Bakery", "INV-102", "85.5", "2026-12-21"],
                ["Dune Studio, Ltd", "INV-103", "240", "2026-12-22"], ["Elm Repairs", "INV-104", "60", "2026-12-23"],
            ])
            let sheet = String(decoding: try self.entries(url)["xl/worksheets/sheet2.xml"]!, as: UTF8.self)
            XCTAssertTrue(sheet.contains(#"<row r="3" ht="20" customHeight="1"><c r="A3" s="0" t="inlineStr"><is><t xml:space="preserve">Cobalt Bakery</t></is></c>"#), sheet)
            XCTAssertTrue(sheet.contains(#"<c r="C3" s="1"><v>85.5</v></c>"#), sheet)
            XCTAssertTrue(sheet.contains(#"<c r="D3" s="2" t="inlineStr"><is><t xml:space="preserve">2026-12-21</t></is></c>"#), "a date cell keeps the date as text")
            XCTAssertTrue(sheet.contains(#"<c r="F2" t="inlineStr"><is><t>keep me</t></is></c>"#))
            XCTAssertTrue(sheet.contains(#"<row r="5"><c r="A5" s="0" t="inlineStr"><is><t xml:space="preserve">Elm Repairs</t></is></c><c r="B5" t="inlineStr"><is><t xml:space="preserve">INV-104</t></is></c><c r="C5" s="1"><v>60</v></c><c r="D5" s="2" t="inlineStr"><is><t xml:space="preserve">2026-12-23</t></is></c></row>"#), "an added row takes the formats above it")
        }
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try entries(url), before, "every part of the workbook reads back as it was")
    }

    func testExcelRefusesARowWithAFormula() async throws {
        let url = try workbook("book.xlsx", log: logHeader,
                               logRows: #"<row r="3"><c r="C3"><f>C2*2</f><v>240</v></c></row>"#)
        let before = try Data(contentsOf: url)
        let tables = try DocumentFiles.tables(at: url)
        let source = tables[0], table = tables[1]
        XCTAssertThrowsError(try table.replace(row: 3, expected: table.read(), with: ["Cobalt Bakery", "INV-102", "85.5", "2026-12-21"])) {
            XCTAssertEqual($0 as? DocumentFailure, .unsupported)
        }
        _ = source
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testOpenInOfficeRefusesTheWrite() throws {
        let url = try workbook("book.xlsx", log: logHeader)
        let table = try DocumentFiles.tables(at: url)[1]
        try file("~$book.xlsx", "lock")
        XCTAssertThrowsError(try table.replace(row: 3, expected: table.read(), with: ["Cobalt Bakery", "INV-102", "85.5", "x"])) {
            XCTAssertEqual($0 as? DocumentFailure, .openElsewhere)
        }
    }

    // MARK: Word

    private func document(_ name: String, extraRow: Bool = true) throws -> URL {
        let cell = { (text: String) in
            #"<w:tc><w:tcPr><w:tcW w:w="3000" w:type="dxa"/></w:tcPr><w:p w14:paraId="0A1B2C3D" w14:textId="77777777" w:rsidR="00AB1234"><w:pPr><w:rPr><w:rFonts w:ascii="Avenir"/></w:rPr></w:pPr>"#
                + (text.isEmpty ? "" : #"<w:r><w:rPr><w:rFonts w:ascii="Avenir"/><w:sz w:val="22"/></w:rPr><w:t>\#(text)</w:t></w:r>"#) + "</w:p></w:tc>"
        }
        let row = { (cells: [String]) in #"<w:tr w14:paraId="11223344" w:rsidTr="00AB1234"><w:trPr><w:trHeight w:val="300"/></w:trPr>"# + cells.map(cell).joined() + "</w:tr>" }
        let header = #"<w:tr><w:trPr><w:tblHeader/></w:trPr>"# + ["Customer", "Invoice", "Amount"].map(cell).joined() + "</w:tr>"
        let body = #"<w:p><w:r><w:t>Payment log</w:t></w:r></w:p><w:tbl><w:tblPr><w:tblW w:w="9000" w:type="dxa"/></w:tblPr><w:tblGrid><w:gridCol w:w="3000"/><w:gridCol w:w="3000"/><w:gridCol w:w="3000"/></w:tblGrid>"#
            + header + row(["Birch &amp; Co", "INV-101", "€120.00"]) + (extraRow ? row(["", "", ""]) : "")
            + #"</w:tbl><w:p><w:r><w:t>Checked by the front desk.</w:t></w:r></w:p><w:sectPr/>"#
        return try zip(name, [
            "[Content_Types].xml": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>"#,
            "_rels/.rels": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>"#,
            "word/document.xml": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml"><w:body>"# + body + "</w:body></w:document>",
        ])
    }

    func testWordTableFillsAnEmptyRowAndAddsRowsThenUndoes() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let url = try document("log.docx")
        let before = try entries(url)
        let table = try DocumentFiles.tables(at: url)[0]
        XCTAssertEqual(try table.read().headers, ["Customer", "Invoice", "Amount"])
        let undo = try await fill(source, table) { state in
            XCTAssertEqual(self.filled(state), self.expected)
            let xml = String(decoding: try self.entries(url)["word/document.xml"]!, as: UTF8.self)
            XCTAssertTrue(xml.contains(#"<w:p w14:paraId="0A1B2C3D" w14:textId="77777777" w:rsidR="00AB1234"><w:pPr><w:rPr><w:rFonts w:ascii="Avenir"/></w:rPr></w:pPr><w:r><w:rPr><w:rFonts w:ascii="Avenir"/></w:rPr><w:t xml:space="preserve">Cobalt Bakery</w:t></w:r></w:p>"#), "the empty row keeps its paragraph and takes its style")
            XCTAssertEqual(xml.components(separatedBy: "w14:paraId=\"11223344\"").count - 1, 2, "added rows carry no copied identifiers")
            XCTAssertTrue(xml.contains("<w:t xml:space=\"preserve\">Elm Repairs</w:t>"))
            XCTAssertTrue(xml.hasSuffix("<w:p><w:r><w:t>Checked by the front desk.</w:t></w:r></w:p><w:sectPr/></w:body></w:document>"))
        }
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try entries(url), before)
    }

    func testWordRefusesMergedCells() throws {
        let url = try document("log.docx")
        var parts = try entries(url)
        let xml = String(decoding: parts["word/document.xml"]!, as: UTF8.self)
            .replacingOccurrences(of: #"<w:tcW w:w="3000" w:type="dxa"/>"#, with: #"<w:tcW w:w="3000" w:type="dxa"/><w:vMerge/>"#)
        parts["word/document.xml"] = Array(xml.utf8)
        var z = try ZipArchive(Data(contentsOf: url))
        try z.write("word/document.xml", parts["word/document.xml"]!)
        try z.data().write(to: url)
        XCTAssertEqual(try DocumentFiles.tables(at: url).count, 0)
    }

    // MARK: PDF

    func testPDFInvoicesFillACSVLog() async throws {
        let pdfs = try [
            pdf("INV-201.pdf", ["Fern Press", "Invoice: INV-201", "Customer: Fern Press", "Amount: €410.00", "Thank you."]),
            pdf("INV-202.pdf", ["Invoice: INV-202", "Customer: Gale Cafe", "Amount: €95.00"]),
            pdf("INV-203.pdf", ["Invoice: INV-203", "Customer: Harbor Print", "Amount: €1,250.00", "Note: net 30"]),
        ]
        let source = try PDFFields(files: pdfs)
        let state = try source.read()
        XCTAssertEqual(state.headers, ["Invoice", "Customer", "Amount"])
        XCTAssertEqual(state.rows[2], ["INV-203", "Harbor Print", "€1,250.00"])

        let log = try file("log.csv", "Invoice,Customer,Amount\nINV-201,Fern Press,€410.00\n")
        let pairs = try DocumentFiles.pairs(target: log.path, sources: pdfs.map(\.path))
        XCTAssertEqual(pairs.count, 1)
        XCTAssertEqual(pairs.first?.key, "Invoice")
        let undo = try await fill(pairs[0].source, pairs[0].table, rows: 2) { _ in
            XCTAssertEqual(try String(contentsOf: log, encoding: .utf8),
                           "Invoice,Customer,Amount\nINV-201,Fern Press,€410.00\nINV-202,Gale Cafe,€95.00\nINV-203,Harbor Print,\"€1,250.00\"\n")
        }
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "Invoice,Customer,Amount\nINV-201,Fern Press,€410.00\n")
    }

    // MARK: Lists and forms

    func testTextListLearnsFromOneItemAndUndoes() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let url = try file("chase.txt", """
            Invoices to chase:
            - INV-101 · Birch & Co · €120.00

            Thanks!
            """)
        let before = try Data(contentsOf: url)
        let table = try XCTUnwrap(DocumentFiles.tables(at: url).first { $0.table == "List 1" })
        let undo = try await fill(source, table) { _ in
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), """
                Invoices to chase:
                - INV-101 · Birch & Co · €120.00
                - INV-102 · Cobalt Bakery · €85.50
                - INV-103 · Dune Studio, Ltd · €240.00
                - INV-104 · Elm Repairs · €60.00

                Thanks!
                """)
        }
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testMarkdownNumberedListCountsOn() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let url = try file("due.md", "# Due\n\n1. INV-101 — 2026-12-20\n")
        let table = try XCTUnwrap(DocumentFiles.tables(at: url).first)
        XCTAssertEqual(table.table, "List 1")
        let undo = try await fill(source, table) { _ in
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8),
                           "# Due\n\n1. INV-101 — 2026-12-20\n2. INV-102 — 2026-12-21\n3. INV-103 — 2026-12-22\n4. INV-104 — 2026-12-23\n")
        }
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# Due\n\n1. INV-101 — 2026-12-20\n")
    }

    private let letter = """
        Payment reminder

        Invoice:
        Customer: ____
        Amount:
        Due: \u{20}

        Dear customer, please find the details above.
        """

    func testFormCompletesTheRecordThePersonStartedAndUndoesExactly() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let url = try file("letter.txt", letter)
        let form = try XCTUnwrap(DocumentFiles.tables(at: url).first)
        XCTAssertEqual(form.table, "Form 1")
        XCTAssertTrue(form.completesRows)
        XCTAssertEqual(try form.read().rows, [["", " ____", "", "  "]], "a blank field keeps its exact spacing; a form has no empty slots")

        let batch = TableBatch(table: form, source: source, key: "Invoice", today: { "2026-12-12" })
        let quiet = await batch.observe()
        XCTAssertNil(quiet, "nothing typed yet")
        try file("letter.txt", letter.replacingOccurrences(of: "Invoice:\n", with: "Invoice: INV-103\n"))
        let typed = try Data(contentsOf: url)
        let offer = await batch.observe()
        let run = try XCTUnwrap(offer)
        XCTAssertEqual(run.preview.rows.map(\.values), [["INV-103", "Dune Studio, Ltd", "€240.00", "2026-12-22"]])
        XCTAssertEqual(run.preview.columns.map(\.destination), ["Customer", "Amount", "Due"])
        let done = await batch.approve(run.id)
        XCTAssertEqual(done?.phase, .done)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains(
            "Invoice: INV-103\nCustomer: Dune Studio, Ltd\nAmount: €240.00\nDue:  2026-12-22\n\nDear"))
        let undone = await batch.undo(run.id)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(try Data(contentsOf: url), typed, "the person's ID stays, the blanks come back")
    }

    func testFormRefusesARecordThatDisagrees() throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let url = try file("letter.txt", "Invoice: INV-102\nCustomer: Someone Else\nAmount:\n")
        let form = try XCTUnwrap(DocumentFiles.tables(at: url).first)
        let batch = TableBatch(table: form, source: source, key: "Invoice", today: { "2026-12-12" })
        let expectation = expectation(description: "review")
        Task {
            let review = await batch.prepare()
            XCTAssertNil(review, "Customer does not match INV-102")
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)
    }

    private func wordBody(_ body: String) throws -> URL {
        try zip("letter.docx", [
            "[Content_Types].xml": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>"#,
            "_rels/.rels": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>"#,
            "word/document.xml": #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml"><w:body>"# + body + "<w:sectPr/></w:body></w:document>",
        ])
    }

    func testWordNumberedListAddsParagraphsAndUndoes() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let item = #"<w:p w14:paraId="5E6F7A8B"><w:pPr><w:pStyle w:val="ListParagraph"/><w:numPr><w:ilvl w:val="0"/><w:numId w:val="3"/></w:numPr></w:pPr><w:r><w:rPr><w:i/></w:rPr><w:t>INV-101</w:t></w:r><w:r><w:t xml:space="preserve"> · Birch &amp; Co</w:t></w:r></w:p>"#
        let url = try wordBody(#"<w:p><w:r><w:t>To chase</w:t></w:r></w:p>"# + item + #"<w:p><w:r><w:t>Signed, the desk</w:t></w:r></w:p>"#)
        let before = try entries(url)
        let table = try XCTUnwrap(DocumentFiles.tables(at: url).first)
        XCTAssertEqual(try table.read().rows.first, ["INV-101", "Birch & Co"])
        let undo = try await fill(source, table) { _ in
            let xml = String(decoding: try self.entries(url)["word/document.xml"]!, as: UTF8.self)
            XCTAssertTrue(xml.contains(#"<w:p><w:pPr><w:pStyle w:val="ListParagraph"/><w:numPr><w:ilvl w:val="0"/><w:numId w:val="3"/></w:numPr></w:pPr><w:r><w:rPr><w:i/></w:rPr><w:t xml:space="preserve">INV-104 · Elm Repairs</w:t></w:r></w:p><w:p><w:r><w:t>Signed"#), xml)
        }
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try entries(url), before)
    }

    func testWordFormKeepsLabelsAndUndoes() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let field = { (label: String, value: String) in
            #"<w:p><w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">\#(label): </w:t></w:r>"# + (value.isEmpty ? "" : #"<w:r><w:t>\#(value)</w:t></w:r>"#) + "</w:p>"
        }
        let url = try wordBody(field("Invoice", "INV-104") + field("Customer", "") + field("Amount", "") + #"<w:p><w:r><w:t>Thank you.</w:t></w:r></w:p>"#)
        let before = try entries(url)
        let form = try XCTUnwrap(DocumentFiles.tables(at: url).first)
        XCTAssertEqual(try form.read().rows, [["INV-104", " ", " "]])
        let batch = TableBatch(table: form, source: source, key: "Invoice", today: { "2026-12-12" })
        let review = await batch.prepare()
        let run = try XCTUnwrap(review)
        let done = await batch.approve(run.id)
        XCTAssertEqual(done?.phase, .done)
        let xml = String(decoding: try entries(url)["word/document.xml"]!, as: UTF8.self)
        XCTAssertTrue(xml.contains(#"<w:p><w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">Customer: </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">Elm Repairs</w:t></w:r></w:p>"#), xml)
        XCTAssertEqual(try form.read().rows, [["INV-104", "Elm Repairs", "€60.00"]])
        let undone = await batch.undo(run.id)
        XCTAssertEqual(undone, .removed)
        XCTAssertEqual(try entries(url), before)
    }

    // MARK: Guards

    func testAnEditAfterReviewStopsTheRunWithoutWriting() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let log = try file("log.csv", "Customer,Invoice,Amount\nBirch & Co,INV-101,€120.00\n")
        let table = try DocumentFiles.tables(at: log)[0]
        let batch = TableBatch(table: table, source: source, key: "Invoice", today: { "2026-12-12" })
        let pending = await batch.prepare()
        let run = try XCTUnwrap(pending)
        let edited = "Customer,Invoice,Amount\nBirch & Co,INV-101,€120.00\nManual,INV-999,€1.00\n"
        try file("log.csv", edited)
        let result = await batch.approve(run.id)
        XCTAssertEqual(result?.phase, .failed(1))
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), edited)
    }

    func testUndoRefusesAfterALaterEdit() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let log = try file("log.csv", "Customer,Invoice,Amount\nBirch & Co,INV-101,€120.00\n")
        let table = try DocumentFiles.tables(at: log)[0]
        let batch = TableBatch(table: table, source: source, key: "Invoice", today: { "2026-12-12" })
        let pending = await batch.prepare()
        let run = try XCTUnwrap(pending)
        _ = await batch.approve(run.id)
        let text = try String(contentsOf: log, encoding: .utf8).replacingOccurrences(of: "Elm Repairs", with: "Elm Repair Co")
        try file("log.csv", text)
        let undone = await batch.undo(run.id)
        XCTAssertEqual(undone, .refused)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), text)
    }

    func testPairsNeedOneNamedDestination() throws {
        let book = try workbook("book.xlsx", log: logHeader)
        XCTAssertThrowsError(try DocumentFiles.pairs(target: book.path, sources: []), "two sheets: name one")
        let pairs = try DocumentFiles.pairs(target: book.path + "#Log", sources: [book.path])
        XCTAssertEqual(pairs.map { try? $0.source.read().table }, ["Invoices"])
        XCTAssertEqual(pairs.first?.key, "Invoice")
    }

    func testUnknownAndBrokenFilesAreRefused() throws {
        XCTAssertThrowsError(try DocumentFiles.tables(at: file("notes.pages", "x")))
        XCTAssertThrowsError(try DocumentFiles.tables(at: file("broken.xlsx", "not a zip")))
        let latin = dir.appendingPathComponent("latin.csv")
        try Data([0x4E, 0x61, 0x6D, 0x65, 0x2C, 0x43, 0x61, 0x66, 0xE9, 0x0A]).write(to: latin)   // "Name,Café" in Latin-1
        XCTAssertThrowsError(try DocumentFiles.tables(at: latin), "only UTF-8 text")
        XCTAssertEqual(try DocumentFiles.tables(at: file("one.csv", "Only\nx\n")).count, 0, "one column is not a table")
    }

    func testUndoRemovesOnlyItsOwnRowsAfterTheFileShrank() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let log = try file("log.csv", "Customer,Invoice,Amount\nBirch & Co,INV-101,€120.00\nOld,INV-001,1\nOlder,INV-002,2\n")
        let table = try DocumentFiles.tables(at: log)[0]
        // The person deletes two rows after the adapter was made.
        let shrunk = try file("log.csv", "Customer,Invoice,Amount\nBirch & Co,INV-101,€120.00\n")
        let before = try Data(contentsOf: shrunk)
        let undo = try await fill(source, table)
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), String(decoding: before, as: UTF8.self))
    }

    func testUndoKeepsTheBlankRowsThePersonHad() async throws {
        let source = try DocumentFiles.tables(at: file("invoices.csv", invoicesCSV), writable: false)[0]
        let log = try file("log.csv", "Customer,Invoice,Amount\nBirch & Co,INV-101,€120.00\n,,\n,,\n,,\n")
        let before = try Data(contentsOf: log)
        let undo = try await fill(source, try DocumentFiles.tables(at: log)[0])
        XCTAssertEqual(undo, .removed)
        XCTAssertEqual(try Data(contentsOf: log), before)
    }

    func testRTFNotWrittenByCocoaIsOnlyASource() throws {
        let rtf = #"{\rtf1\ansi{\fonttbl\f0 Helvetica;}{\header Page 1\par}\f0 Customer\tab Invoice\tab Amount\par Birch\tab INV-101\tab 120\par}"#
        let url = try file("log.rtf", rtf)
        let tables = try DocumentFiles.tables(at: url)
        XCTAssertEqual(tables.count, 1)
        XCTAssertFalse(tables[0].isWritable)
        XCTAssertThrowsError(try DocumentFiles.pairs(target: url.path, sources: [url.path]))
    }

    func testWordRefusesToOverwriteACellWithAPicture() throws {
        let url = try document("log.docx")
        var z = try ZipArchive(Data(contentsOf: url))
        let xml = String(decoding: try z.read("word/document.xml"), as: UTF8.self)
        let empty = #"<w:rFonts w:ascii="Avenir"/></w:rPr></w:pPr></w:p>"#
        let range = try XCTUnwrap(xml.range(of: empty, options: .backwards))
        let picture = xml.replacingCharacters(in: range, with: #"<w:rFonts w:ascii="Avenir"/></w:rPr></w:pPr><w:r><w:drawing/></w:r></w:p>"#)
        try z.write("word/document.xml", Array(picture.utf8))
        try z.data().write(to: url)
        let before = try Data(contentsOf: url)
        let table = try DocumentFiles.tables(at: url)[0]
        let state = try table.read()
        XCTAssertEqual(state.rows[1], ["", "", ""])
        XCTAssertThrowsError(try table.replace(row: 3, expected: state, with: ["Cobalt Bakery", "INV-102", "€85.50"]))
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testNamesWithAHashKeepTheWholePath() {
        XCTAssertEqual(DocumentFiles.split("/tmp/Log #2.csv").0.path, "/tmp/Log #2.csv")
        XCTAssertNil(DocumentFiles.split("/tmp/Log #2.csv").1)
        XCTAssertEqual(DocumentFiles.split("/tmp/Log #2.xlsx#Log").0.path, "/tmp/Log #2.xlsx")
        XCTAssertEqual(DocumentFiles.split("/tmp/Log #2.xlsx#Log").1, "Log")
    }

    func testLineMapEditsAreExactInverses() {
        for text in ["a\nb", "a\nb\n", "a\r\nb\r\n", "a\rb"] {
            let map = LineMap(text)
            let inserted = map.text.replacingCharacters(in: map.insert(after: 1, "c").range, with: map.insert(after: 1, "c").text)
            let again = LineMap(inserted)
            XCTAssertEqual(again.line(2), "c")
            XCTAssertEqual(again.text.replacingCharacters(in: again.remove(2).range, with: ""), text)
        }
    }

    func testZipRoundTripKeepsUnchangedEntries() throws {
        let url = try document("log.docx")
        let z = try ZipArchive(Data(contentsOf: url))
        let copy = try ZipArchive(z.data())
        XCTAssertEqual(copy.names, z.names)
        for name in z.names { XCTAssertEqual(try copy.read(name), try z.read(name)) }
    }
}
