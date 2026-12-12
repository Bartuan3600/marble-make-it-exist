import AppKit
import CoreText
import PDFKit
import XCTest
@testable import PipCore

/// What Eti noticed in the last 90 seconds, and the opened PDF. Every file here is made up.
final class ActivityLogTests: XCTestCase {
    private var dir: URL!
    private let start = Date(timeIntervalSince1970: 1_000_000)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("trail-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func window(_ title: String, at seconds: Double, app: String = "com.apple.Preview") -> ActivitySignal {
        ActivitySignal(at: start + seconds, bundleID: app, what: .window(title: title))
    }

    private func document(_ name: String, _ text: String = "Text", at seconds: Double) -> ActivitySignal {
        ActivitySignal(at: start + seconds, bundleID: "com.apple.Preview",
                       what: .document(file: URL(fileURLWithPath: "/made-up/\(name)"), text: text))
    }

    private func table(_ name: String, _ headers: [String] = ["Statement no."], at seconds: Double) -> ActivitySignal {
        ActivitySignal(at: start + seconds, bundleID: "com.apple.Numbers", what: .table(name: name, headers: headers))
    }

    // MARK: Log

    func testForgetsAfterNinetySeconds() {
        var log = ActivityLog()
        log.add(document("a.pdf", at: 0))
        log.add(table("Log", at: 30))
        XCTAssertEqual(log.recent(now: start + 89).count, 2)
        XCTAssertEqual(log.recent(now: start + 90), [table("Log", at: 30)])
        log.prune(now: start + 90)
        XCTAssertEqual(log.recent(now: start + 31), [table("Log", at: 30)])
        XCTAssertTrue(log.add(document("a.pdf", at: 95)), "Seen again after it was forgotten: new")
    }

    func testTheSameDocumentOrTableOnlyGetsANewTime() {
        var log = ActivityLog()
        XCTAssertTrue(log.add(document("a.pdf", at: 0)))
        XCTAssertTrue(log.add(table("Log", at: 10)))
        XCTAssertFalse(log.add(document("a.pdf", at: 60)))
        XCTAssertFalse(log.add(table("Log", at: 70)))
        XCTAssertEqual(log.recent(now: start + 120), [document("a.pdf", at: 60), table("Log", at: 70)])
        XCTAssertTrue(log.add(document("a.pdf", "Corrected", at: 71)), "New text is news")
        XCTAssertTrue(log.add(table("Log", ["Other"], at: 72)))
        XCTAssertEqual(log.recent(now: start + 72).count, 3)
    }

    func testAWindowCountsOnceWhileItStaysInFront() {
        var log = ActivityLog()
        XCTAssertTrue(log.add(window("a", at: 0)))
        XCTAssertFalse(log.add(window("a", at: 1)))
        XCTAssertTrue(log.add(window("b", at: 2)))
        XCTAssertTrue(log.add(window("a", at: 3)))
        XCTAssertEqual(log.recent(now: start + 3), [window("a", at: 1), window("b", at: 2), window("a", at: 3)])
    }

    func testASlowPDFGoesWhereItWasSeen() {
        var log = ActivityLog()
        log.add(window("a.pdf", at: 0))
        log.add(table("Log", at: 5))
        XCTAssertTrue(log.add(document("a.pdf", at: 1)))
        XCTAssertEqual(log.recent(now: start + 5), [window("a.pdf", at: 0), document("a.pdf", at: 1), table("Log", at: 5)])
        log.add(table("Log", at: 2))
        XCTAssertEqual(log.recent(now: start + 5).last, table("Log", at: 5), "A time never goes back")
    }

    func testKeepsFortyAndDropsWindowsFirst() {
        var log = ActivityLog()
        log.add(document("a.pdf", at: 0))
        for index in 1...60 { log.add(window("\(index)", at: Double(index) / 10)) }
        let kept = log.recent(now: start + 6)
        XCTAssertEqual(kept.count, 40)
        XCTAssertEqual(kept.first, document("a.pdf", at: 0))
        XCTAssertEqual(kept.last, window("60", at: 6))
        for index in 0..<50 { log.add(document("\(index).pdf", at: 7)) }
        XCTAssertEqual(log.recent(now: start + 7).count, 40)
    }

    func testClear() {
        var log = ActivityLog()
        log.add(document("a.pdf", at: 0))
        log.clear()
        XCTAssertEqual(log.recent(now: start), [])
    }

    func testIsNeverCodable() {
        XCTAssertFalse((ActivityLog() as Any) is any Encodable)
        XCTAssertFalse((window("a", at: 0) as Any) is any Encodable)
    }

    // MARK: Siblings

    func testSiblingsAreThePDFsOfTheSameFolder() throws {
        let files = FileManager.default
        for name in ["10.pdf", "2.PDF", "1.pdf", ".hidden.pdf", "notes.txt"] {
            try Data("x".utf8).write(to: dir.appendingPathComponent(name))
        }
        try files.createDirectory(at: dir.appendingPathComponent("folder.pdf"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("folder.pdf/deep.pdf"))
        try files.createSymbolicLink(at: dir.appendingPathComponent("link.pdf"),
                                     withDestinationURL: dir.appendingPathComponent("1.pdf"))
        let opened = dir.appendingPathComponent("10.pdf")
        XCTAssertEqual(ActivityLog.siblings(of: opened).map(\.lastPathComponent), ["1.pdf", "2.PDF", "10.pdf"])
        XCTAssertTrue(ActivityLog.siblings(of: opened).contains(opened))
        XCTAssertEqual(ActivityLog.siblings(of: opened, limit: 2).map(\.lastPathComponent), ["1.pdf", "10.pdf"])
        XCTAssertEqual(ActivityLog.siblings(of: opened, limit: 0), [])
        for name in ["link.pdf", "gone.pdf", "notes.txt", "folder.pdf"] {
            XCTAssertEqual(ActivityLog.siblings(of: dir.appendingPathComponent(name)), [], name)
        }
    }

    // MARK: PDF text

    private func pdf(_ name: String, pages: [String], options: [CFString: Any] = [:]) throws -> URL {
        let url = dir.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, options as CFDictionary))
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for page in pages {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: page, attributes: [.font: font])), context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    private func text(_ url: URL) -> String? { OpenedPDF.Version(of: url).flatMap(OpenedPDF.text(of:)) }

    func testReadsTheTextOfAPDF() throws {
        let read = try XCTUnwrap(text(pdf("a.pdf", pages: ["Commission statement", "Statement no.: NL-2041"])))
        XCTAssertTrue(read.contains("Commission statement"))
        XCTAssertTrue(read.contains("Statement no.: NL-2041"))
    }

    func testABrokenLockedEmptyOrLongPDFGivesNothing() throws {
        let broken = dir.appendingPathComponent("broken.pdf")
        try Data("%PDF-1.4 not really".utf8).write(to: broken)
        XCTAssertNil(text(broken))
        // CoreGraphics encrypts only when there is an owner password too.
        let locked = try pdf("locked.pdf", pages: ["Secret"], options: [kCGPDFContextUserPassword: "made-up", kCGPDFContextOwnerPassword: "owner"])
        XCTAssertEqual(PDFDocument(url: locked)?.isLocked, true)
        XCTAssertNil(text(locked))
        XCTAssertNil(text(try pdf("owner.pdf", pages: ["Secret"], options: [kCGPDFContextOwnerPassword: "made-up"])))
        XCTAssertNil(text(try pdf("scan.pdf", pages: [""])))
        XCTAssertNotNil(text(try pdf("20.pdf", pages: Array(repeating: "Page", count: 20))))
        XCTAssertNil(text(try pdf("21.pdf", pages: Array(repeating: "Page", count: 21))))
        XCTAssertNil(OpenedPDF.Version(of: dir.appendingPathComponent("gone.pdf")))
    }

    func testATooLargePDFIsNotOpened() throws {
        let url = try pdf("large.pdf", pages: ["Text"])
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(OpenedPDF.maxBytes) + 1)
        try handle.close()
        XCTAssertNil(text(url))
    }

    func testAChangedFileIsANewVersion() throws {
        let url = try pdf("a.pdf", pages: ["One"])
        let first = OpenedPDF.Version(of: url)
        XCTAssertNotNil(first)
        XCTAssertEqual(first, OpenedPDF.Version(of: url))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: url.path)
        XCTAssertNotEqual(first, OpenedPDF.Version(of: url))
    }

    func testOnlyALocalPDFIsAFile() {
        XCTAssertEqual(OpenedPDF.file(named: "file:///made-up/Nordlicht%20May.PDF")?.path, "/made-up/Nordlicht May.PDF")
        for other in ["https://example.com/a.pdf", "file://server/a.pdf", "file:///made-up/log.numbers", "/made-up/a.pdf", ""] {
            XCTAssertNil(OpenedPDF.file(named: other), other)
        }
    }
}
