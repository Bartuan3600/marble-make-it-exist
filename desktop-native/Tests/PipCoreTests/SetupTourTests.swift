import XCTest
@testable import PipCore

final class SetupTourTests: XCTestCase {
    func testOnlyInstalledAppsAreVisitedAndOnlyConnectedOnesWork() {
        let here: Set = ["com.apple.Numbers", "com.apple.mail", "com.microsoft.Outlook"]
        let tour = SetupTour.thisMac(watched: "Mail") { here.contains($0) }
        XCTAssertEqual(tour.stops.map(\.name), ["Numbers", "Mail", "Outlook"])
        XCTAssertEqual(tour.working.map(\.name), ["Numbers", "Mail"])
        XCTAssertEqual(tour.line(at: tour.stops[2]), "Outlook: not connected yet")
        XCTAssertEqual(tour.summary, "Eti can start in Numbers and Mail")
    }

    func testNumbersIsFoundUnderItsOlderAndItsNewerID() {
        for id in NumbersApp.ids {
            let tour = SetupTour.thisMac(watched: "Mail") { $0 == id }
            XCTAssertEqual(tour.working.map(\.bundleID), [id])
            XCTAssertEqual(NumbersApp.pick(front: nil, isRunning: { _ in false }, isInstalled: { $0 == id }), id)
            XCTAssertEqual(NumbersApp.pick(front: id, isRunning: { _ in true }, isInstalled: { _ in true }), id)
        }
        XCTAssertEqual(SetupTour.thisMac(watched: "") { NumbersApp.ids.contains($0) }.stops.count, 1)
        XCTAssertEqual(NumbersApp.pick(front: "com.apple.mail", isRunning: { $0 == NumbersApp.ids[1] }, isInstalled: { _ in true }),
                       NumbersApp.ids[1])
        XCTAssertTrue(NumbersDocument.script.contains("Application('\(NumbersApp.ids[0])')"), "script(_:) replaces this text")
    }

    func testARealWalkNeverReportsFindings() {
        let tour = SetupTour.thisMac(watched: "Mail") { _ in true }
        XCTAssertFalse(tour.isPreview)
        XCTAssertTrue(tour.links.isEmpty)
        XCTAssertTrue(tour.stops.allSatisfy { $0.hits.isEmpty && $0.line == nil })
    }

    func testTheLimitKeepsWhatWorks() {
        let tour = SetupTour.thisMac(watched: " mail , Notion", limit: 3) { _ in true }
        XCTAssertEqual(tour.stops.map(\.name), ["Numbers", "Mail", "Notion"])
    }

    func testNothingInstalled() {
        let tour = SetupTour.thisMac(watched: "Mail") { _ in false }
        XCTAssertTrue(tour.stops.isEmpty)
        XCTAssertEqual(tour.summary, "None of the apps Eti works with are on this Mac")
    }

    func testThePreviewIsMarkedAndItsLinksJoinItsStops() {
        let tour = SetupTour.preview
        let ids = Set(tour.stops.map(\.id))
        XCTAssertTrue(tour.isPreview)
        XCTAssertTrue(tour.working.isEmpty)
        XCTAssertTrue(tour.links.allSatisfy { ids.contains($0.from) && ids.contains($0.to) })
        XCTAssertEqual(tour.summary, "Found 2 routines in 4 apps")
    }
}
