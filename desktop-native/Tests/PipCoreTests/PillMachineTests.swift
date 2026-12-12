import XCTest
@testable import PipCore

final class PillMachineTests: XCTestCase {
    private typealias M = PillMachine
    private let offer = Samples.offer

    private func shown() -> M {
        var m = M()
        XCTAssertEqual(m.handle(.feed(Samples.snapshot(Samples.current))), [])
        XCTAssertEqual(m.phase, .offer(offer))
        return m
    }

    private func timerToken(_ effects: [M.Effect], seconds: Double, file: StaticString = #filePath, line: UInt = #line) -> Int {
        guard case .timer(let token, let s)? = effects.last else {
            XCTFail("expected a timer, got \(effects)", file: file, line: line)
            return -1
        }
        XCTAssertEqual(s, seconds, file: file, line: line)
        return token
    }

    // MARK: Watching

    func testWatchingShowsNothing() {
        var m = M()
        XCTAssertNil(m.face)
        XCTAssertFalse(m.isVisible)
        XCTAssertFalse(m.keysActive)
        XCTAssertEqual(m.handle(.feed(Samples.snapshot(Samples.empty))), [])
        XCTAssertEqual(m.handle(.feed(nil)), [])
        XCTAssertEqual(m.phase, .watching)
        for event in [M.Event.accept, .waveOff, .toggleWhy, .undo, .timer(1)] {
            XCTAssertEqual(m.handle(event), [], "\(event)")
            XCTAssertEqual(m.phase, .watching)
        }
    }

    func testOfferFace() throws {
        let m = shown()
        let face = try XCTUnwrap(m.face)
        XCTAssertEqual(face.text, "Follow up Mon 14 Dec?")
        XCTAssertEqual(face.accessory, .key(yes: false))
        XCTAssertNil(face.why)
        XCTAssertFalse(face.demo)
        XCTAssertTrue(face.clickAccepts)
        XCTAssertTrue(m.keysActive)
    }

    func testAnOfferPipCannotDoIsNotShown() {
        var m = M()
        XCTAssertEqual(m.handle(.feed(Samples.snapshot(Samples.draftCurrentAndParked))), [])
        XCTAssertEqual(m.phase, .watching, "a reminder draft has no follow-up day; Pip stays quiet")
    }

    // MARK: Yes -> working -> done

    func testAcceptWorkingDone() throws {
        var m = shown()
        XCTAssertEqual(m.handle(.accept), [.act(.accept, offer)], "the yes goes to the feed first")
        XCTAssertEqual(m.phase, .working(offer, step: 1))
        XCTAssertEqual(m.face?.text, "Step 1 of 3")
        XCTAssertEqual(m.face?.accessory, .progress(step: 1, of: 3))
        XCTAssertTrue(m.keysActive)
        XCTAssertEqual(m.face?.canStop, true)

        XCTAssertEqual(m.handle(.feedAnswered(offerID: offer.offerID, Samples.accepted)), [.save(offer)])
        XCTAssertEqual(m.phase, .working(offer, step: 2))
        XCTAssertTrue(m.keysActive)
        XCTAssertEqual(m.handle(.progress(offerID: offer.offerID, step: 3)), [])
        XCTAssertEqual(m.phase, .working(offer, step: 3))
        XCTAssertFalse(m.keysActive)
        XCTAssertEqual(m.face?.canStop, false)

        let token = timerToken(m.handle(.saved(offerID: offer.offerID, .saved)), seconds: 30)
        XCTAssertEqual(m.phase, .done("Done: follow-up Mon 14 Dec", undo: offer))
        XCTAssertEqual(m.face?.accessory, .undo)

        XCTAssertEqual(m.handle(.timer(token)), [])
        XCTAssertEqual(m.phase, .watching)
    }

    func testRecordedLocallyCannotAuthorizeALiveSave() {
        var m = shown()
        _ = m.handle(.accept)
        let effects = m.handle(.feedAnswered(offerID: offer.offerID, .recorded))
        XCTAssertFalse(effects.contains(.save(offer)))
        guard case .failed = m.phase else { return XCTFail("No backend confirmation") }
    }

    func testSecondYesDoesNothing() {
        var m = shown()
        XCTAssertEqual(m.handle(.accept).count, 1)
        XCTAssertEqual(m.handle(.accept), [])
        _ = m.handle(.feedAnswered(offerID: offer.offerID, Samples.accepted))
        XCTAssertEqual(m.handle(.accept), [])
        XCTAssertEqual(m.handle(.feedAnswered(offerID: offer.offerID, Samples.accepted)), [], "a late duplicate answer never saves again")
    }

    func testAlreadySavedSaysSo() {
        var m = shown()
        _ = m.handle(.accept)
        _ = m.handle(.feedAnswered(offerID: offer.offerID, Samples.accepted))
        _ = m.handle(.saved(offerID: offer.offerID, .alreadySaved))
        XCTAssertEqual(m.phase, .done("Already saved: follow-up Mon 14 Dec", undo: offer))
    }

    // MARK: Failures

    func testStaleEndsTheOfferAndSavesNothing() {
        var m = shown()
        _ = m.handle(.accept)
        let effects = m.handle(.feedAnswered(offerID: offer.offerID, .stale))
        XCTAssertFalse(effects.contains(.save(offer)))
        XCTAssertEqual(m.phase, .failed("That offer ended. Nothing was saved."))
        let token = timerToken(effects, seconds: 5)
        XCTAssertEqual(m.handle(.saved(offerID: offer.offerID, .saved)), [], "a save result out of order is ignored")
        _ = m.handle(.timer(token))
        XCTAssertEqual(m.phase, .watching)
    }

    func testUnknownAcknowledgementSavesNothing() {
        var m = shown()
        _ = m.handle(.accept)
        let effects = m.handle(.feedAnswered(offerID: offer.offerID, .unknown("timeout")))
        XCTAssertFalse(effects.contains(.save(offer)))
        XCTAssertEqual(m.phase, .failed("Etc. could not confirm the offer. Nothing was saved."))
    }

    func testSaveFailureIsShownAsFailureNeverAsDone() {
        var m = shown()
        _ = m.handle(.accept)
        _ = m.handle(.feedAnswered(offerID: offer.offerID, Samples.accepted))
        _ = m.handle(.saved(offerID: offer.offerID, .failed("Reminders access is off. Nothing was saved.")))
        XCTAssertEqual(m.phase, .failed("Reminders access is off. Nothing was saved."))
        XCTAssertEqual(m.face?.accessory, PillFace.Accessory.none)
    }

    func testAnswerForAnotherOfferIsIgnored() {
        var m = shown()
        _ = m.handle(.accept)
        XCTAssertEqual(m.handle(.feedAnswered(offerID: "offer-other", Samples.accepted)), [])
        XCTAssertEqual(m.phase, .working(offer, step: 1))
        _ = m.handle(.feedAnswered(offerID: offer.offerID, Samples.accepted))
        XCTAssertEqual(m.handle(.saved(offerID: "offer-other", .saved)), [])
        XCTAssertEqual(m.phase, .working(offer, step: 2))
    }

    // MARK: Wave off

    func testWaveOffHidesAtOnceAndTellsTheFeed() {
        var m = shown()
        XCTAssertEqual(m.handle(.waveOff), [.act(.dismiss, offer)])
        XCTAssertEqual(m.phase, .watching)
        // The feed may still list it for a moment: it must not come back.
        XCTAssertEqual(m.handle(.feed(Samples.snapshot(Samples.current))), [])
        XCTAssertEqual(m.phase, .watching)
    }

    func testWaveOffWhileWorkingIsIgnored() {
        var m = shown()
        _ = m.handle(.accept)
        XCTAssertEqual(m.handle(.waveOff), [])
        XCTAssertEqual(m.phase, .working(offer, step: 1))
    }

    // MARK: Parked and ended offers

    func testOfferEndsWhenTheFeedDropsIt() {
        var m = shown()
        _ = m.handle(.feed(Samples.snapshot(Samples.empty)))
        XCTAssertEqual(m.phase, .watching)
    }

    func testOfferHidesWhenParked() {
        var m = shown()
        var parked = Samples.snapshot(Samples.empty)
        parked.revision = 2
        parked.parked = [ParkedOffer(offerID: offer.offerID, revision: offer.revision)]
        _ = m.handle(.feed(parked))
        XCTAssertEqual(m.phase, .watching, "the window was left or typed in: nothing on screen")
        _ = m.handle(.feed(Samples.snapshot(Samples.current)))
        XCTAssertEqual(m.phase, .offer(offer), "back in the window with the same content: current again")
    }

    func testFeedDownOrClosedHidesTheOffer() {
        var m = shown()
        _ = m.handle(.feed(nil))
        XCTAssertEqual(m.phase, .watching)
    }

    func testANewOfferReplacesTheShownOne() {
        var m = shown()
        _ = m.handle(.toggleWhy)
        let next = Samples.snapshot(offerID: "offer-b", revision: 5, proposalID: "prop-2", caseID: "INV-411", due: "2026-12-17")
        _ = m.handle(.feed(next))
        guard case .offer(let now) = m.phase else { return XCTFail("no offer") }
        XCTAssertEqual(now.offerID, "offer-b")
        XCTAssertEqual(now.due.iso, "2026-12-17")
        XCTAssertNil(m.face?.why, "the why card belongs to the old offer")
    }

    func testAnOldAnswerNeverActsOnANewOffer() {
        var m = shown()
        _ = m.handle(.accept)
        _ = m.handle(.feedAnswered(offerID: offer.offerID, .stale))
        let next = Samples.snapshot(offerID: "offer-b", revision: 5, proposalID: "prop-2", caseID: "INV-411", due: "2026-12-17")
        _ = m.handle(.feed(next))
        XCTAssertEqual(m.phase, .failed("That offer ended. Nothing was saved."), "the honest line stays its time")
        XCTAssertEqual(m.handle(.feedAnswered(offerID: offer.offerID, Samples.accepted)), [])
        XCTAssertEqual(m.handle(.accept), [], "yes is only for an offer that is on screen")
    }

    func testNextOfferWaitsUntilDoneIsOver() {
        var m = shown()
        _ = m.handle(.accept)
        _ = m.handle(.feedAnswered(offerID: offer.offerID, Samples.accepted))
        let token = timerToken(m.handle(.saved(offerID: offer.offerID, .saved)), seconds: 30)
        let next = Samples.snapshot(offerID: "offer-b", revision: 5, proposalID: "prop-2", caseID: "INV-411", due: "2026-12-17")
        _ = m.handle(.feed(next))
        XCTAssertEqual(m.phase, .done("Done: follow-up Mon 14 Dec", undo: offer))
        _ = m.handle(.timer(token))
        guard case .offer(let now) = m.phase else { return XCTFail("the waiting offer should show") }
        XCTAssertEqual(now.offerID, "offer-b")
    }

    // MARK: Why

    func testWhyByKeyAndByHover() throws {
        var m = shown()
        _ = m.handle(.hover(true))
        var why = try XCTUnwrap(m.face?.why)
        XCTAssertEqual(why.what, "Follow-up: Mon 14 Dec 2026 · INV-204")
        XCTAssertEqual(why.reason, "Reply names a payment date (Fri 11 Dec) → follow up next workday. More detail here.")
        XCTAssertEqual(why.source, "From 2 past runs")
        _ = m.handle(.hover(false))
        XCTAssertNil(m.face?.why)
        _ = m.handle(.toggleWhy)
        why = try XCTUnwrap(m.face?.why)
        _ = m.handle(.toggleWhy)
        XCTAssertNil(m.face?.why)
    }

    func testOwnKeyPressDoesNotHideTheOfferButLeavingDoes() {
        // Pip's own key counts as typing for the watcher: it parks the offer for a moment.
        var m = shown()
        let token = timerToken(m.handle(.toggleWhy), seconds: 1.5)
        var parked = Samples.snapshot(Samples.empty)
        parked.revision = 2
        parked.parked = [ParkedOffer(offerID: offer.offerID, revision: offer.revision)]
        _ = m.handle(.feed(parked))
        XCTAssertEqual(m.phase, .offer(offer), "no flicker after Pip's own key")
        XCTAssertNotNil(m.face?.why)
        // Still parked when the grace is over: the person really left.
        _ = m.handle(.timer(token))
        XCTAssertEqual(m.phase, .watching)
    }

    func testOwnKeyGraceDoesNotKeepAnEndedOffer() {
        var m = shown()
        _ = m.handle(.toggleWhy)
        _ = m.handle(.feed(Samples.snapshot(Samples.empty)))   // not parked: gone
        XCTAssertEqual(m.phase, .watching)
    }

    // MARK: Undo

    private func done() -> (M, Int) {
        var m = shown()
        _ = m.handle(.accept)
        _ = m.handle(.feedAnswered(offerID: offer.offerID, Samples.accepted))
        let token = timerToken(m.handle(.saved(offerID: offer.offerID, .saved)), seconds: 30)
        return (m, token)
    }

    func testUndoRemoved() {
        var (m, doneToken) = done()
        XCTAssertEqual(m.handle(.undo), [.undo(offer)])
        XCTAssertEqual(m.phase, .undoing(offer))
        XCTAssertEqual(m.handle(.timer(doneToken)), [], "the Done timer must not hide a running Undo")
        XCTAssertEqual(m.phase, .undoing(offer))
        let token = timerToken(m.handle(.undone(.removed)), seconds: 3)
        XCTAssertEqual(m.phase, .done("Undone. The reminder is gone.", undo: nil))
        XCTAssertEqual(m.face?.accessory, PillFace.Accessory.none)
        _ = m.handle(.timer(token))
        XCTAssertEqual(m.phase, .watching)
    }

    func testUndoRefusedWhenEditedByHand() {
        var (m, _) = done()
        _ = m.handle(.undo)
        _ = m.handle(.undone(.refused))
        XCTAssertEqual(m.phase, .failed("You changed it, so I left it."))
    }

    func testUndoOnlyFromDone() {
        var m = shown()
        XCTAssertEqual(m.handle(.undo), [])
        _ = m.handle(.accept)
        XCTAssertEqual(m.handle(.undo), [])
    }

    func testHoverKeepsUndoUnderThePointer() {
        var (m, token) = done()
        XCTAssertEqual(m.handle(.hover(true)), [])
        XCTAssertEqual(m.handle(.timer(token)), [], "the old timer is void while the pointer rests on the pill")
        XCTAssertEqual(m.phase, .done("Done: follow-up Mon 14 Dec", undo: offer))
        let again = timerToken(m.handle(.hover(false)), seconds: 3)
        _ = m.handle(.timer(again))
        XCTAssertEqual(m.phase, .watching)
    }

    // MARK: Demo

    func testDemoOfferUsesTheSameMachineAndIsMarked() throws {
        var m = M()
        let demo = PillOffer.demo(today: DayDate(iso: "2026-12-12")!)
        XCTAssertTrue(demo.isDemo)
        XCTAssertEqual(demo.due.iso, "2026-12-14")
        XCTAssertEqual(m.handle(.demo(demo)), [])
        XCTAssertEqual(m.face?.demo, true)
        // The feed has no demo offer; an empty feed must not end it.
        _ = m.handle(.feed(Samples.snapshot(Samples.empty)))
        XCTAssertEqual(m.phase, .offer(demo))
        // Nothing is saved before the yes.
        XCTAssertEqual(m.handle(.accept), [.act(.accept, demo)])
        _ = m.handle(.feedAnswered(offerID: demo.offerID, .recorded))
        XCTAssertEqual(m.face?.demo, true)
    }

    func testARealOfferReplacesTheDemoOffer() {
        var m = M()
        _ = m.handle(.demo(PillOffer.demo(today: DayDate(iso: "2026-12-12")!)))
        _ = m.handle(.feed(Samples.snapshot(Samples.current)))
        XCTAssertEqual(m.phase, .offer(offer))
    }

    func testWarnStateIsReservedAndCanBeWavedOff() {
        // Nothing produces .warn yet (mistake-catcher comes later); the face and exit exist.
        XCTAssertEqual(PillFace(text: "x", accessory: .none, mood: .leaving, demo: false, why: nil, clickAccepts: false).clickAccepts, false)
        XCTAssertEqual(M.Phase.warn("This reply is INV-118, not INV-204"), .warn("This reply is INV-118, not INV-204"))
    }

    func testTheDogsMoodFollowsThePhase() {
        var m = M()
        _ = m.handle(.demo(PillOffer.demo(today: DayDate(iso: "2026-12-12")!)))
        XCTAssertEqual(m.face?.mood, .offer)
        _ = m.handle(.accept)
        XCTAssertEqual(m.face?.mood, .working)
        guard case .working(let offer, _) = m.phase else { return XCTFail("not working") }
        _ = m.handle(.feedAnswered(offerID: offer.offerID, .recorded))
        _ = m.handle(.saved(offerID: offer.offerID, .saved))
        XCTAssertEqual(m.face?.mood, .done)
        _ = m.handle(.undo)
        _ = m.handle(.undone(.refused))
        XCTAssertEqual(m.face?.mood, .leaving)
    }
}
