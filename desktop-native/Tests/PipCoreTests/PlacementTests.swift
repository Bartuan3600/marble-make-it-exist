import XCTest
@testable import PipCore

final class PlacementTests: XCTestCase {
    private let area = CGRect(x: 0, y: 70, width: 1710, height: 1003)   // a Dock of 70 pt at the bottom
    private let bottom: CGFloat = 70

    private func pick(focus: CGRect?, canReadFocus: Bool = true) -> PillSlot {
        PillPlacement.pick(area: area, bottom: bottom, focus: focus, canReadFocus: canReadFocus)
    }

    func testWithoutAccessibilityPipKeepsToTheBottomRight() {
        XCTAssertEqual(pick(focus: nil, canReadFocus: false), .right)
        XCTAssertEqual(pick(focus: CGRect(x: 0, y: 0, width: 10, height: 10), canReadFocus: false), .right)
    }

    func testNothingFocusedMeansBottomCentre() {
        XCTAssertEqual(pick(focus: nil), .centre)
        XCTAssertEqual(pick(focus: .zero), .centre)
    }

    func testFocusedControlElsewhereLeavesTheCentre() {
        XCTAssertEqual(pick(focus: CGRect(x: 400, y: 600, width: 900, height: 300)), .centre)
    }

    func testTextFieldAtTheBottomCentreMovesPipToTheRight() {
        XCTAssertEqual(pick(focus: CGRect(x: 500, y: 80, width: 700, height: 90)), .right)
    }

    func testTextFieldUnderCentreAndRightMovesPipToTheLeft() {
        XCTAssertEqual(pick(focus: CGRect(x: 500, y: 80, width: 1200, height: 90)), .left)
    }

    func testAnEditorThatFillsTheScreenLeavesOnlyTheRightCorner() {
        XCTAssertEqual(pick(focus: area), .right)
    }

    func testSlotsSitOnTheGivenEdgeInsideTheVisibleArea() {
        for slot in PillSlot.allCases {
            let rect = PillPlacement.groupRect(slot, area: area, bottom: bottom)
            XCTAssertEqual(rect.minY, bottom, "the dog peeks from the top of the Dock area")
            XCTAssertTrue(area.contains(rect), "\(slot)")
        }
        XCTAssertEqual(PillPlacement.groupRect(.centre, area: area, bottom: bottom).midX, area.midX)
        XCTAssertEqual(PillPlacement.groupRect(.right, area: area, bottom: bottom).maxX, area.maxX - 24)
        XCTAssertEqual(PillPlacement.groupRect(.left, area: area, bottom: bottom).minX, 24)
    }

    func testDockOnTheSideShiftsTheSlotsWithTheVisibleArea() {
        let side = CGRect(x: 80, y: 0, width: 1630, height: 1073)   // Dock on the left
        XCTAssertEqual(PillPlacement.groupRect(.left, area: side, bottom: 0).minX, 104)
        XCTAssertEqual(PillPlacement.groupRect(.centre, area: side, bottom: 0).midX, side.midX)
    }
}
