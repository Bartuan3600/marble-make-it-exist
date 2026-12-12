import XCTest
@testable import PipCore

final class RecordAccessTests: XCTestCase {
    func testNamesOnlyWhatIsOffInAFixedOrder() {
        XCTAssertEqual(RecordAccess.missing(accessibility: true, screenRecording: true, inputMonitoring: true), [])
        XCTAssertEqual(RecordAccess.missing(accessibility: true, screenRecording: false, inputMonitoring: false),
                       [.screenRecording, .inputMonitoring])
        XCTAssertEqual(RecordAccess.missing(accessibility: false, screenRecording: true, inputMonitoring: false),
                       [.accessibility, .inputMonitoring])
    }

    func testMessageMatchesTheEngineWording() {
        XCTAssertEqual(RecordAccess.message([]), "")
        XCTAssertEqual(RecordAccess.message([.screenRecording, .inputMonitoring]),
                       "Turn on Etc. in Privacy & Security › Screen Recording, Input Monitoring, " +
                       "then quit and reopen Etc. and record again.")
    }

    func testEachNeedOpensItsOwnPane() {
        XCTAssertEqual(RecordAccess.Need.allCases.map(\.pane),
                       ["Privacy_Accessibility", "Privacy_ScreenCapture", "Privacy_ListenEvent"])
    }
}
