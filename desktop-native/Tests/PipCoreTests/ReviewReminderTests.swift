import XCTest
@testable import PipCore

final class ReviewReminderTests: XCTestCase {
    private let start = ContinuousClock.now
    private func time(_ seconds: Int) -> ContinuousClock.Instant { start + .seconds(seconds) }

    func testOffByDefaultAndNeverWhenPresent() {
        var reminder = ReviewReminder<Int>()
        XCTAssertNil(reminder.update(waitingFor: 1, away: true, now: start))
        XCTAssertNil(reminder.update(waitingFor: 1, away: true, now: time(80)))
        reminder.isEnabled = true
        for second in 81...400 {
            XCTAssertNil(reminder.update(waitingFor: 1, away: false, now: time(second)))
        }
    }

    func testOnePerReviewAndReturnCancelsShortAbsences() throws {
        var reminder = ReviewReminder<Int>()
        reminder.isEnabled = true
        for (second, away) in [(0, true), (44, false), (50, true), (94, true)] {
            XCTAssertNil(reminder.update(waitingFor: 1, away: away, now: time(second)))
        }
        let notice = try XCTUnwrap(reminder.update(waitingFor: 1, away: true, now: time(95)))
        for second in 95...150 {
            XCTAssertNil(reminder.update(waitingFor: 1, away: true, now: time(second)))
        }
        XCTAssertEqual(reminder.visible, notice)
        reminder.dismiss(notice)
        XCTAssertNil(reminder.visible)
        reminder.snooze(notice, now: time(151))
        XCTAssertNil(reminder.update(waitingFor: 1, away: true, now: time(600)))
    }

    func testSnoozeOnlyReopensThatNoticeOnRequest() throws {
        var reminder = ReviewReminder<Int>()
        reminder.isEnabled = true
        _ = reminder.update(waitingFor: 1, away: true, now: start)
        let first = try XCTUnwrap(reminder.update(waitingFor: 1, away: true, now: time(45)))
        reminder.snooze(first, now: time(48))
        XCTAssertNil(reminder.visible)
        XCTAssertNil(reminder.update(waitingFor: 1, away: true, now: time(347)))
        let next = try XCTUnwrap(reminder.update(waitingFor: 1, away: true, now: time(348)))
        XCTAssertNotEqual(first, next)
        reminder.dismiss(first)
        reminder.snooze(first, now: time(349))
        XCTAssertEqual(reminder.visible, next)
        _ = reminder.update(waitingFor: 1, away: false, now: time(350))
        XCTAssertNil(reminder.visible)
        XCTAssertNil(reminder.update(waitingFor: 1, away: true, now: time(420)))
        XCTAssertNil(reminder.update(waitingFor: 1, away: true, now: time(480)))
    }

    func testPauseExpiryReplacementAndStop() throws {
        var reminder = ReviewReminder<Int>()
        reminder.isEnabled = true
        _ = reminder.update(waitingFor: 1, away: true, now: start)
        XCTAssertNil(reminder.update(waitingFor: 1, away: true, paused: true, now: time(45)))
        XCTAssertNil(reminder.update(waitingFor: 1, away: true, now: time(60)))
        XCTAssertNil(reminder.update(waitingFor: 1, away: true, now: time(104)))
        let old = try XCTUnwrap(reminder.update(waitingFor: 1, away: true, now: time(105)))
        XCTAssertNil(reminder.update(waitingFor: 2, away: true, now: time(106)))
        XCTAssertNil(reminder.visible)
        reminder.snooze(old, now: time(107))
        let new = try XCTUnwrap(reminder.update(waitingFor: 2, away: true, now: time(151)))
        reminder.dismiss(old)
        XCTAssertEqual(reminder.visible, new)
        XCTAssertNil(reminder.update(waitingFor: nil, away: true, now: time(160)))
        XCTAssertNil(reminder.visible)
        XCTAssertNil(reminder.update(waitingFor: nil, away: true, now: time(200)))
        _ = reminder.update(waitingFor: 3, away: true, now: time(201))
        for second in [2001, 2002, 2050, 10000] {
            XCTAssertNil(reminder.update(waitingFor: 3, away: true, now: time(second)))
        }
    }

    func testDisableWhileWaitingOrVisibleCancels() throws {
        var reminder = ReviewReminder<Int>()
        reminder.isEnabled = true
        _ = reminder.update(waitingFor: 1, away: true, now: start)
        reminder.isEnabled = false
        XCTAssertNil(reminder.update(waitingFor: 1, away: true, now: time(50)))
        reminder.isEnabled = true
        _ = reminder.update(waitingFor: 2, away: true, now: time(60))
        XCTAssertNotNil(reminder.update(waitingFor: 2, away: true, now: time(105)))
        reminder.isEnabled = false
        XCTAssertNil(reminder.visible)
        reminder.isEnabled = true
        XCTAssertNil(reminder.update(waitingFor: 2, away: true, now: time(110)))
        XCTAssertNil(reminder.update(waitingFor: 2, away: true, now: time(160)))
    }
}
