import XCTest
@testable import PipCore

final class OfferInputTests: XCTestCase {
    @MainActor func testSwitchWhileDisplayingFinalTranscriptRetiresTheInstruction() async throws {
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        input.show(try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current))))
        input.onInstruction = { _ in XCTFail("No instruction after losing the review") }
        input.onStatus = { [weak input] status in
            if status.heardFinal { input?.show(nil) }
        }
        input.press()
        input.release()
        let deliver = try XCTUnwrap(mic.completion)
        deliver("Use Wednesday")
        deliver("Stop")
        XCTAssertNil(input.status.heard)
        XCTAssertNil(input.status.intent)
        XCTAssertFalse(input.status.listening)
    }

    @MainActor func testPauseWhileTypingCannotSendTextToAnOldReview() async throws {
        let input = OfferInput(voice: FakeVoice())
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        input.show(key)
        input.press()
        input.onInstruction = { _ in XCTFail("No instruction after pausing") }
        input.onStatus = { [weak input] status in
            if !status.listening { input?.show(nil) }
        }
        input.type("Stop", for: key)
        XCTAssertFalse(input.status.listening)
    }

    @MainActor func testPartialSpeechIsVisibleOnlyDuringItsCaptureAndNeverAuthorizes() async throws {
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        var sample = Samples.snapshot(Samples.current)
        let key = try XCTUnwrap(ReviewTarget(snapshot: sample))
        var notes = [Instruction]()
        input.onInstruction = { notes.append($0) }
        input.show(key)
        XCTAssertFalse(input.status.listening)
        input.press()
        let old = try XCTUnwrap(mic.onPreview)
        XCTAssertTrue(input.status.listening && input.status.micAvailable)
        XCTAssertNotNil(input.status.listenEndsAt)
        old(.level(2.5))
        XCTAssertEqual(input.status.level, 1)
        old(.level(.nan))
        XCTAssertEqual(input.status.level, 0)
        old(.partial("Yes"))
        XCTAssertEqual(input.status.heard, "Yes")
        XCTAssertFalse(input.status.heardFinal)
        XCTAssertNil(input.status.intent)
        XCTAssertTrue(notes.isEmpty)
        input.release()
        XCTAssertFalse(input.status.listening)
        XCTAssertNil(input.status.listenEndsAt)
        old(.partial("Cancel"))
        XCTAssertEqual(input.status.heard, "Yes")
        mic.completion?("Yes, but only the first two")
        XCTAssertEqual(input.status.intent, .edit("only the first two"))
        XCTAssertTrue(input.status.heardFinal)
        XCTAssertEqual(notes.map(\.intent), [.edit("only the first two")])
        sample.current?.revision += 1
        input.show(ReviewTarget(snapshot: sample))
        XCTAssertNil(input.status.heard)
        input.press()
        old(.partial("Stop"))
        XCTAssertNil(input.status.heard)
        input.cancel()
        XCTAssertNil(input.status.intent)
        XCTAssertEqual(notes.count, 1)
        mic.allowed = false
        input.press()
        XCTAssertFalse(input.status.micAvailable)
        XCTAssertFalse(input.status.listening)
    }

    @MainActor func testSilentByDefaultAndOnlySafePhrases() async throws {
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        let sample = Samples.snapshot(Samples.current)
        let key = try XCTUnwrap(ReviewTarget(snapshot: sample))
        input.show(key, cue: .followUp)
        XCTAssertTrue(mic.utterances.isEmpty)
        input.speakOffers = true
        input.show(nil)
        input.show(key, cue: .followUp)
        input.show(key, cue: .followUp)
        XCTAssertEqual(mic.utterances, ["A follow-up is ready for review."])
        XCTAssertEqual(OfferCue.rows(3).phrase, "Same for the other three?")
        XCTAssertFalse(mic.utterances.joined().contains("INV"))
        XCTAssertEqual(mic.starts, 0)
    }

    @MainActor func testPTTAndTypingDeliverTheSameBoundCorrection() async throws {
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        input.show(key)
        var notes = [Instruction]()
        input.onInstruction = { notes.append($0) }
        input.press()
        input.press()
        XCTAssertEqual(mic.starts, 1)
        let result = try XCTUnwrap(mic.completion)
        input.release()
        result("Yes, but make it Wednesday.")
        result("Stop")
        XCTAssertEqual(notes.count, 1)
        input.type("Yes, but make it Wednesday.", for: key)
        XCTAssertEqual(notes.count, 2)
        XCTAssertEqual(notes.first, notes.last)
        XCTAssertEqual(notes.first?.intent, .edit("make it Wednesday."))
        input.press()
        input.release()
        mic.completion?("Yes")
        XCTAssertEqual(notes.last?.intent, .confirmManually)
    }

    @MainActor func testLostPermissionCancelBackgroundTypedAndNewOfferIgnoreLateSpeech() async throws {
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        var sample = Samples.snapshot(Samples.current)
        let key = try XCTUnwrap(ReviewTarget(snapshot: sample))
        sample.current?.revision += 1
        let changed = try XCTUnwrap(ReviewTarget(snapshot: sample))
        var notes = [Instruction]()
        input.onInstruction = { notes.append($0) }
        input.show(key)
        mic.allowed = false
        input.press()
        XCTAssertEqual(input.state, .unavailable)
        input.type("Why Monday?", for: key)
        XCTAssertEqual(notes.map(\.intent), [.why])
        mic.allowed = true
        input.press()
        mic.completion?("Yes")
        input.release()
        input.press()
        let old = try XCTUnwrap(mic.completion)
        input.cancel()
        input.press()
        input.release()
        old("Use tomorrow")
        let pending = try XCTUnwrap(mic.completion)
        input.type("Use Friday", for: key)
        pending("Stop")
        input.press()
        input.release()
        let late = try XCTUnwrap(mic.completion)
        input.show(changed)
        late("Stop")
        input.type("Make it Monday", for: key)
        XCTAssertEqual(notes.map(\.intent), [.why, .edit("Use Friday")])
        XCTAssertEqual(input.state, .idle)
        input.show(nil)
        input.press()
        late("Approve")
        XCTAssertEqual(notes.count, 2)
    }

    @MainActor func testWhyEditAndPendingStopUseSeparateRequests() async throws {
        let sample = Samples.snapshot(Samples.current)
        let key = try XCTUnwrap(ReviewTarget(snapshot: sample))
        let offer = try XCTUnwrap(sample.current)
        let id = offer.offerID
        let http = FakeHTTP(replies: [
            (202, #"{"offer_id":"\#(id)","mode":"pending","revision":1}"#),
            (200, #"{"offer_id":"\#(id)","mode":"dismissed","stopped":true,"forwarded":false}"#)])
        let client = FeedClient(port: 8765, http: http)
        let store = FakeReminderStore()
        let service = ActionService(target: ReminderTarget(store: store), book: ReceiptBook(url: nil))
        let driver = PillDriver(actions: service) { _, _ in XCTFail("No approval or save"); return .stale }
        driver.send(.feed(sample))
        let why = await driver.respond(to: try XCTUnwrap(Instruction("Why Monday?", for: key)), via: client)
        XCTAssertEqual(why, .explanation(offer.proposal.why))
        XCTAssertTrue(http.requests.isEmpty)
        let note = try XCTUnwrap(Instruction("Make it Wednesday", for: key))
        let result = await driver.respond(to: note, via: client)
        XCTAssertEqual(result, .pending)
        XCTAssertEqual(driver.pendingCorrection, key)
        driver.send(.feed(sample))
        driver.send(.accept)
        XCTAssertFalse(driver.machine.keysActive)
        let repeatNote = await driver.respond(to: note, via: client)
        XCTAssertEqual(repeatNote, .stale)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(Samples.current.utf8)) as? [String: Any])
        var current = try XCTUnwrap(object["current"] as? [String: Any])
        current["state"] = ["mode": "pending", "proposal": NSNull()] as [String: Any]
        object["current"] = current
        let pending = try FeedSnapshot.decode(JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(pending.current)
        XCTAssertEqual(pending.pending?.offerID, id)
        driver.send(.feed(pending))
        let stopped = await driver.respond(to: try XCTUnwrap(Instruction("Stop", for: key)), via: client)
        XCTAssertEqual(stopped, .stopped)
        XCTAssertNil(driver.pendingCorrection)
        XCTAssertEqual(store.createCalls, 0)
        XCTAssertEqual(http.requests.count, 2)
        let bodies = try http.requests.map { request in
            try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        }
        XCTAssertEqual(bodies.compactMap { $0["action"] as? String }, ["note", "dismiss"])
        XCTAssertEqual(bodies.compactMap { $0["user_note"] as? String }, ["Make it Wednesday"])
        XCTAssertEqual(bodies.compactMap { $0["offer_id"] as? String }, [id, id])
    }

    @MainActor func testChangedMailRejectsOldTextAndApprovalRequiresNewReview() async throws {
        var sample = Samples.snapshot(Samples.current)
        let key = try XCTUnwrap(ReviewTarget(snapshot: sample))
        let http = FakeHTTP(replies: [])
        let client = FeedClient(port: 8765, http: http)
        let store = FakeReminderStore()
        let service = ActionService(target: ReminderTarget(store: store), book: ReceiptBook(url: nil))
        let driver = PillDriver(actions: service, stepHold: 0) { _, _ in .stale }
        driver.send(.feed(sample))
        sample.current?.offerID = "next"
        sample.current?.proposal.proposalID = "replacement"
        sample.current?.revision += 1
        driver.send(.feed(sample))
        let response = await driver.respond(to: try XCTUnwrap(Instruction("Wednesday", for: key)), via: client)
        XCTAssertEqual(response, .stale)
        XCTAssertTrue(http.requests.isEmpty)
        XCTAssertEqual(store.createCalls, 0)
    }

    @MainActor func testStopBeforeNativeCallAndAfterVerifiedCreate() async throws {
        let store = FakeReminderStore()
        let service = ActionService(target: ReminderTarget(store: store), book: ReceiptBook(url: nil))
        let offer = Samples.offer
        let before = await service.save(offer: offer, forwarded: true, stopped: { true })
        guard case .failed = before else { return XCTFail("Should stop before create") }
        XCTAssertEqual(store.createCalls, 0)
        let driver = PillDriver(actions: service, stepHold: 0, sleep: { delay in
            if delay > 1 { try? await Task.sleep(for: .seconds(1)) }
        }) { _, _ in Samples.accepted }
        let done = expectation(description: "read back")
        driver.onChange = { [weak driver] _ in
            if case .working(let offer, 3) = driver?.machine.phase {
                driver?.stopSaving(offerID: offer.offerID, revision: offer.revision)
            }
            if case .done(_, let undo) = driver?.machine.phase, undo != nil { done.fulfill() }
        }
        driver.send(.feed(Samples.snapshot(Samples.current)))
        driver.send(.accept)
        await fulfillment(of: [done], timeout: 1)
        XCTAssertEqual(store.createCalls, 1)
        let removed = await service.undo(proposalID: offer.proposalID)
        XCTAssertEqual(removed, .removed)
    }

    func testUnsafeAndEmptyTextCannotReachTheFeed() throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        for text in ["", "  ", "Make it\nFriday", "\u{202e}Approve", String(repeating: "e", count: 281)] {
            XCTAssertNil(Instruction(text, for: key))
        }
        XCTAssertEqual(Instruction("Why Monday?", for: key)?.intent, .why)
        XCTAssertEqual(Instruction("Stop!", for: key)?.intent, .stop)
        XCTAssertEqual(Instruction("No thanks.", for: key)?.intent, .stop)
        XCTAssertNotEqual(Instruction("No?", for: key)?.intent, .stop)
        XCTAssertNotEqual(Instruction("Do not stop", for: key)?.intent, .stop)
    }
}

@MainActor private final class FakeVoice: LocalVoice {
    var utterances = [String]()
    var starts = 0
    var allowed = true
    var isAvailable: Bool { allowed }
    var onPreview: (@MainActor @Sendable (VoicePreview) -> Void)?
    var completion: (@MainActor (String?) -> Void)?
    func speak(_ cue: OfferCue) { utterances.append(cue.phrase) }
    func begin(_ result: @escaping @MainActor (String?) -> Void) -> Bool {
        guard allowed else { return false }
        starts += 1
        completion = result
        return true
    }
    func end() {}
    func cancel() { completion = nil }
}
