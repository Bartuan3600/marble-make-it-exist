import XCTest
import PipCore

final class PermissionChecklistTests: XCTestCase {
    func testOneClickPerPermissionInRecordingFirstOrder() {
        var access = Access()
        access.numbers = .notAsked
        let expected: [PermissionKind] = [.accessibility, .screenRecording, .inputMonitoring,
                                          .numbers, .reminders, .microphone]
        var attempted = Set<PermissionKind>()
        for kind in expected {
            XCTAssertEqual(access.nextPermission(attempted: attempted, numbersInstalled: true), kind)
            attempted.insert(kind)
        }
        XCTAssertNil(access.nextPermission(attempted: attempted, numbersInstalled: true))
        XCTAssertFalse(access.recordingReady)
        XCTAssertEqual(access.nextPermission(attempted: [], numbersInstalled: true), .accessibility)
    }

    func testPreflightAndRevocation() {
        var access = Access()
        XCTAssertEqual(access.missingForRecording, [.accessibility, .screenRecording, .inputMonitoring])
        access.accessibility = .allowed
        access.screenRecording = .allowed
        XCTAssertEqual(access.missingForRecording, [.inputMonitoring])
        access.inputMonitoring = .allowed
        XCTAssertTrue(access.recordingReady)
        XCTAssertEqual(access.nextPermission(attempted: [], numbersInstalled: true), .numbers)
        XCTAssertEqual(access.nextPermission(attempted: [], numbersInstalled: false), .reminders)
        access.screenRecording = .denied
        XCTAssertFalse(access.recordingReady)
        XCTAssertEqual(access.nextPermission(attempted: [], numbersInstalled: false), .screenRecording)
    }

    func testOptionalAndUnavailablePermissions() {
        var access = Access()
        access.accessibility = .allowed
        access.screenRecording = .allowed
        access.inputMonitoring = .allowed
        access.reminders = .denied
        access.microphone = .later
        XCTAssertTrue(access.recordingReady)
        XCTAssertNil(access.nextPermission(attempted: [.reminders], numbersInstalled: false))
        access.numbers = .allowed
        access.reminders = .allowed
        access.microphone = .allowed
        XCTAssertTrue(PermissionKind.allCases.allSatisfy { $0.grant(access) == .allowed })
        XCTAssertNil(access.nextPermission(attempted: [], numbersInstalled: true))
    }
}
