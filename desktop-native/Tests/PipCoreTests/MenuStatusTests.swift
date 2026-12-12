import XCTest
@testable import PipCore

final class MenuStatusTests: XCTestCase {
    private func status(welcomed: Bool = true, watching: Bool = true, numbersOn: Bool = true, denied: Bool = false,
                        mailOn: Bool = true, apps: String = "Mail",
                        backend: BackendStatus = .watching(apps: "Mail")) -> MenuStatus {
        MenuStatus(welcomed: welcomed, watching: watching, numbersOn: numbersOn, numbersDenied: denied,
                   mailOn: mailOn, apps: apps, backend: backend)
    }

    func testNamesWhatIsWatched() {
        let all = status()
        XCTAssertEqual(all.title, "Eti is watching")
        XCTAssertEqual(all.detail, "Numbers and Mail")
        XCTAssertNil(all.fix)
        XCTAssertEqual(status(mailOn: false, backend: .noRepo).detail, "Numbers")
        XCTAssertEqual(status(apps: "Mail, Safari").detail, "Numbers, Mail and Safari")
    }

    func testBlockedMailIsNeverCalledWatched() {
        let blocked = status(backend: .needsAccessibility(app: "Etc."))
        XCTAssertEqual(blocked.title, "Eti is watching Numbers")
        XCTAssertEqual(blocked.detail, "Mail needs Accessibility access")
        XCTAssertEqual(blocked.fix, .mailAccess)
        let alone = status(numbersOn: false, backend: .serverStopped(code: 1))
        XCTAssertEqual(alone.title, "Eti sees nothing yet")
        XCTAssertEqual(alone.detail, "Mail is not watched")
        XCTAssertEqual(alone.fix, .mailSettings)
        XCTAssertNil(status(backend: .starting).fix)
    }

    func testDeniedNumbersIsNeverCalledWatched() {
        let denied = status(denied: true)
        XCTAssertEqual(denied.title, "Eti is watching Mail")
        XCTAssertEqual(denied.detail, "Numbers needs Automation access")
        XCTAssertEqual(denied.fix, .numbers)
    }

    func testPausedAndNotSetUp() {
        XCTAssertEqual(status(watching: false, backend: .paused).title, "Eti is paused")
        XCTAssertNil(status(watching: false, backend: .needsAccessibility(app: "Etc.")).fix)
        XCTAssertEqual(status(welcomed: false, watching: false).fix, .setUp)
        XCTAssertEqual(status(numbersOn: false, mailOn: false).detail, "Both routines are paused")
    }
}
