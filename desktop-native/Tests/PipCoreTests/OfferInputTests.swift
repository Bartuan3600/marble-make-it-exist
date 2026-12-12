import XCTest
@testable import PipCore

final class OfferInputTests: XCTestCase {
    func testModelMayOnlySuggestSpokenNamesAndLocalExclusions() async {
        let request = "From now on please leave out Acme."
        XCTAssertEqual(Instruction.checkedSuggestion("acme", in: request, naming: false),
                       .rule("Always skip Acme", .routine))
        for response in ["NONE", "Ac", "Fern Press", "Yes", "Acme everywhere"] {
            XCTAssertNil(Instruction.checkedSuggestion(response, in: request, naming: false))
        }
        XCTAssertEqual(Instruction.checkedSuggestion("weekly invoices", in: "Maybe Weekly Invoices", naming: true),
                       .name("Weekly Invoices"))
        XCTAssertNil(Instruction.checkedSuggestion("Other", in: "Maybe Weekly Invoices", naming: true))
        let direct = await Instruction.suggestRoutine("Always skip Acme", naming: false)
        XCTAssertNil(direct, "Deterministic instructions must skip the model")
        XCTAssertFalse(Instruction.mightDescribeRoutine("Only the first two", naming: false))
        XCTAssertFalse(Instruction.mightDescribeRoutine("Yes", naming: true))
    }

    func testInterruptedSpeechCannotSaveOrConfirmAnything() {
        var words = UtteranceEnd()
        words.interrupted = true
        for intent in [Instruction.Intent.approve, .save, .name("Weekly"), .rule("Always skip Acme", .routine)] {
            XCTAssertFalse(words.accepts(intent))
        }
        XCTAssertTrue(words.accepts(.stop))
        XCTAssertTrue(words.accepts(.edit("skip one")))
    }

    @MainActor func testLateSpeechExtendsOnlyToTwelveSeconds() async throws {
        let target = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        for cutoff in [false, true] {
            let mic = FakeVoice()
            let input = OfferInput(voice: mic)
            var clock = ContinuousClock.now
            input.now = { clock }
            input.listenAfterOffers = true
            input.onStatus = { _ in }
            var notes: [Instruction] = []
            input.onInstruction = { notes.append($0) }
            input.show(target, cue: .followUp)
            let preview = try XCTUnwrap(mic.onPreview)
            clock += .milliseconds(4700)
            preview(.partial("Yes, but"))
            XCTAssertEqual(try XCTUnwrap(input.status.listenEndsAt).timeIntervalSinceNow, 2, accuracy: 0.3)
            clock += .milliseconds(900)
            preview(.partial("Yes, but skip one"))
            if cutoff {
                for _ in 0..<7 {
                    clock += .seconds(1)
                    preview(.level(0.002))
                    preview(.level(0.12))
                }
            }
            mic.completion?("Yes, but skip one")
            XCTAssertEqual(notes.map(\.intent), cutoff ? [] : [.edit("skip one")])
        }
    }

    @MainActor func testRuleThenSaveUsesFreshCaptureOnSameTable() async throws {
        struct Rows: TableWriter {
            let name: String
            let rows: [[String]]
            func read() throws -> TableState {
                TableState(documentID: "/tmp/Test.numbers", sheet: "Ledger", table: name,
                           headers: ["Invoice", "Vendor"], rows: rows)
            }
            func replace(row: Int, expected: TableState, with values: [String]) throws {
                XCTFail("No writes from a routine instruction")
            }
        }
        let example = ["INV-101", "Fern"]
        let batch = TableBatch(table: Rows(name: "Paid", rows: [example, ["", ""], ["", ""]]),
                               source: Rows(name: "Inbox", rows: [example, ["INV-102", "Acme"], ["INV-103", "Oak"]]),
                               key: "Invoice")
        let run = await batch.prepare()
        let target = ReviewTarget.table(try XCTUnwrap(run?.id))
        try await checkVisiblePromptRecovery(target)
        try checkModelRecovery(target)
        try await checkSilentStreamsAndNumbersAnswers(target)
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        var notes: [Instruction] = []
        input.listenAfterOffers = true
        input.onStatus = { _ in }
        input.onInstruction = { notes.append($0) }
        var clock = ContinuousClock.now
        input.now = { clock }
        input.listenWhileVisible = true
        input.show(target, cue: .rows(2))
        XCTAssertNil(input.status.listenEndsAt)
        XCTAssertFalse(input.holdingTalkKey)
        clock += .seconds(45)
        let silent = try XCTUnwrap(mic.completion)
        silent(nil)
        XCTAssertTrue(mic.active)
        silent("Yes")
        XCTAssertTrue(notes.isEmpty)
        clock += .seconds(45)
        let first = try XCTUnwrap(mic.completion)
        first("Yes, but always skip Acme.")
        input.showPrompt(target, cue: .confirmRule)
        first("Yes")
        XCTAssertEqual(notes.map(\.intent), [.rule("always skip Acme", .routine)])
        mic.onPreview?(.partial("Yes"))
        clock += .milliseconds(1501)
        mic.onPreview?(.level(0.001))
        mic.completion?("Yes")
        input.showPrompt(target, cue: .saveRoutine)
        mic.completion?("Save this as Weekly Invoices.")
        XCTAssertEqual(mic.starts, 4)
        input.show(nil)
        input.show(target)
        XCTAssertTrue(mic.active)
        let lowConfidence = try XCTUnwrap(mic.completion)
        mic.onPreview?(.partial("Yes"))
        lowConfidence(nil)
        XCTAssertTrue(mic.active)
        lowConfidence("Yes")
        XCTAssertTrue(mic.active)
        mic.onPreview?(.partial("unclear"))
        mic.completion?(nil)
        XCTAssertTrue(mic.active)
        mic.onPreview?(.partial("unclear"))
        mic.completion?(nil)
        XCTAssertFalse(mic.active, "Repeated recognition failures stop after two retries")
        input.show(nil)
        input.show(target)
        let late = try XCTUnwrap(mic.completion)
        input.show(nil)
        XCTAssertFalse(mic.active)
        late("Yes")
        XCTAssertTrue(Instruction.requestsRunWithRule("Yes. But always skip Acme."))
        XCTAssertFalse(Instruction.requestsRunWithRule("Always skip Acme."))
        XCTAssertEqual(notes.map(\.intent), [.rule("always skip Acme", .routine), .approve, .name("Weekly Invoices")])
        XCTAssertEqual(Instruction("Never include Acme everywhere.", for: target)?.intent,
                       .rule("Never include Acme", .everywhere))
        XCTAssertEqual(Instruction("Always skip Acme", for: target)?.intent, .rule("Always skip Acme", .routine))
        XCTAssertEqual(Instruction("Save", for: target)?.intent, .save)
        XCTAssertEqual(Instruction("Name it Weekly invoices", for: target)?.intent, .name("Weekly invoices"))
        XCTAssertEqual(Instruction("Save?", for: target)?.intent, .edit("Save?"))
        XCTAssertEqual(Instruction("Save", for: .open(UUID()))?.intent, .approve)
        XCTAssertNil(Instruction("Always skip\nAcme", for: target))
    }

    @MainActor private func checkSilentStreamsAndNumbersAnswers(_ target: ReviewTarget) async throws {
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        var events: [OfferInput.Diagnostic] = []
        var notes: [Instruction] = []
        var now = ContinuousClock.now
        input.now = { now }
        input.listenAfterOffers = true
        input.listenWhileVisible = true
        input.canResumeListening = { true }
        input.onStatus = { _ in }
        input.onDiagnostic = { events.append($0) }
        input.onInstruction = { notes.append($0) }
        input.show(target, cue: .rows(2))
        input.sleep = { _ in await Task.yield() }
        for i in 0..<8 {
            let previous = try XCTUnwrap(mic.completion)
            now += .seconds(i % 3 + 1)
            previous(i.isMultiple(of: 2) ? nil : " ")
            XCTAssertFalse(mic.active)
            previous("Yes")
            for _ in 0..<100 where !mic.active { await Task.yield() }
            XCTAssertTrue(mic.active)
            XCTAssertTrue(notes.isEmpty)
            input.show(target, cue: .rows(2))
            XCTAssertEqual(mic.starts, i + 2, "Redrawing must not restart the same stream")
        }
        XCTAssertEqual(events.filter { $0 == .restartingSilentStream }.count, 8)
        mic.completion?(nil)
        input.show(nil)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertFalse(mic.active, "Dismissal cancels a scheduled renewal")
        for answer in ["Yes.", "Yeah", "Yep", "Ja!", "Okay", "Go", "Do it"] {
            input.showPrompt(target, cue: .confirmRule)
            mic.onPreview?(.partial(answer))
            now += .milliseconds(1499)
            mic.onPreview?(.level(0.001))
            XCTAssertTrue(mic.active)
            now += .milliseconds(1)
            mic.onPreview?(.level(0.001))
            mic.completion?(answer)
            XCTAssertEqual(notes.last?.intent, .approve, answer)
            XCTAssertEqual(events.last, .intentApprove)
        }
        XCTAssertEqual(notes.count, 7)
        for words in ["Jes", "Ja?", "Yeah, but skip one", "Go away", "Nein", "Yes but", "Okay no"] {
            XCTAssertNotEqual(Instruction(words, for: target)?.intent, .approve)
            input.showPrompt(target, cue: .confirmRule)
            mic.onPreview?(.partial(words))
            mic.completion?("Ja")
            XCTAssertEqual(notes.count, 7, words)
        }
        input.show(nil)
    }

    @MainActor private func checkModelRecovery(_ target: ReviewTarget) throws {
        for scenario in ["same", "dismissed", "cancelled", "hidden", "stale", "off", "manual", "reenabled", "race"] {
            let mic = FakeVoice()
            let input = OfferInput(voice: mic)
            input.listenAfterOffers = true
            input.listenWhileVisible = true
            input.canResumeListening = { scenario != "hidden" }
            input.onStatus = { _ in }
            input.onInstruction = { _ in XCTFail("Stale speech delivered after model switch") }
            var now = ContinuousClock.now
            input.now = { now }
            input.show(target, cue: .rows(2))
            let old = try XCTUnwrap(mic.completion)
            now += .seconds(20)
            mic.lastCaptureFailure = .recognizerFailed
            if scenario == "race" {
                input.resumeAfterModelReady()
                XCTAssertEqual(mic.starts, 1, "Do not interrupt a working stream")
                old(nil)
                XCTAssertEqual(mic.starts, 2, "Use the newly ready engine once")
                mic.completion?(nil)
                XCTAssertEqual(mic.starts, 2, "Another failure must not loop")
                input.show(nil)
                continue
            }
            old(nil)
            XCTAssertFalse(mic.active)
            XCTAssertEqual(input.state, .unavailable)
            XCTAssertEqual(mic.starts, 1, "An OS failure must not trigger the silent-stream retry loop")
            mic.lastCaptureFailure = nil
            switch scenario {
            case "dismissed": input.show(nil)
            case "cancelled": input.cancel()
            case "stale": input.show(.open(UUID()))
            case "off": input.listenAfterOffers = false
            case "manual": input.press(); input.cancel()
            case "reenabled": input.listenAfterOffers = false; input.listenAfterOffers = true
            default: break
            }
            let starts = mic.starts
            input.resumeAfterModelReady()
            input.resumeAfterModelReady()
            old("Yes")
            XCTAssertEqual(mic.starts, starts + (scenario == "same" ? 1 : 0), scenario)
            XCTAssertEqual(mic.active, scenario == "same", scenario)
            input.show(nil)
        }
    }

    @MainActor private func checkVisiblePromptRecovery(_ target: ReviewTarget) async throws {
        for scenario in ["grant", "declined", "dismissed", "inactive", "busy", "unavailable", "startFailure"] {
            let mic = FakeVoice()
            mic.allowed = scenario == "startFailure"
            mic.askable = !["busy", "unavailable", "startFailure"].contains(scenario)
            mic.failStarts = scenario == "startFailure" ? 1 : 0
            let input = OfferInput(voice: mic)
            input.listenAfterOffers = true
            input.listenWhileVisible = true
            input.sleep = { _ in await Task.yield() }
            input.onStatus = { _ in }
            input.canResumeListening = { scenario != "inactive" }
            var events: [OfferInput.Diagnostic] = []
            input.onDiagnostic = { events.append($0) }
            input.show(target, cue: .rows(2))
            if scenario == "dismissed" { input.show(nil) }
            mic.allowed = !["declined", "unavailable"].contains(scenario)
            mic.answer?()
            XCTAssertFalse(mic.active, "Permission callback alone is never sufficient")
            for _ in 0..<100 where !mic.active { await Task.yield() }
            if ["grant", "busy", "startFailure"].contains(scenario) {
                XCTAssertTrue(mic.active, scenario)
                XCTAssertEqual(events.last, .automaticStarted)
                XCTAssertTrue(events.contains(.retrying))
                if scenario == "grant" { XCTAssertTrue(events.contains(.accessGranted)) }
                if scenario == "startFailure" { XCTAssertTrue(events.contains(.captureFailed)) }
            } else {
                XCTAssertFalse(mic.active, scenario)
                if scenario == "inactive" { XCTAssertEqual(events.last, .inactiveWindow) }
                if scenario == "unavailable" { XCTAssertEqual(events.filter { $0 == .retrying }.count, 2) }
            }
            input.show(nil)
        }
    }

    @MainActor func testSilenceDetachesCaptureBeforeHidingIndicatorAndIgnoresLateSpeech() async throws {
        let mic = FakeVoice()
        var input: OfferInput? = OfferInput(voice: mic)
        input?.listenAfterOffers = true
        input?.onInstruction = { _ in XCTFail("No instruction from silence or stale speech") }
        input?.onStatus = { status in
            if !status.listening { XCTAssertFalse(mic.active) }
        }
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        input?.show(key, cue: .followUp)
        let old = try XCTUnwrap(mic.completion)
        input?.release()
        old(nil)
        XCTAssertEqual(input?.state, .idle)
        input?.press()
        XCTAssertTrue(mic.active)
        input = nil
        XCTAssertFalse(mic.active)
        old("Use tomorrow")
    }

    @MainActor func testStoppingOnFirstVisibleIndicatorPreventsCapture() async throws {
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        input.listenAfterOffers = true
        input.onStatus = { [weak input] status in
            if status.listening { input?.cancel() }
        }
        input.show(try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current))), cue: .followUp)
        XCTAssertEqual(mic.starts, 0)
        XCTAssertFalse(input.status.listening)
    }

    @MainActor func testAutomaticWindowRequiresOptInVisibleStatusPermissionAndANewCue() async throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        for scenario in ["default", "hidden", "denied", "no-cue", "eligible"] {
            let mic = FakeVoice()
            let input = OfferInput(voice: mic)
            input.listenAfterOffers = scenario != "default"
            mic.allowed = scenario != "denied"
            if scenario != "hidden" { input.onStatus = { _ in } }
            input.show(key, cue: scenario == "no-cue" ? nil : .followUp)
            let expected = scenario == "eligible"
            XCTAssertEqual(input.status.listening, expected, scenario)
            if expected {
                let end = try XCTUnwrap(input.status.listenEndsAt)
                XCTAssertEqual(end.timeIntervalSinceNow, 5, accuracy: 0.5)
            }
            mic.allowed = true
            input.listenAfterOffers = true
            input.show(key, cue: .followUp)
            input.show(nil)
            input.show(key, cue: .followUp)
            XCTAssertEqual(mic.starts, expected ? 1 : 0, scenario)
            XCTAssertFalse(input.status.listening)
        }
    }

    @MainActor func testAutoCaptureStopsAtFiveSecondsAndAllowsOnlyOneFinalCorrection() async throws {
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        var notes = [Instruction]()
        input.onInstruction = { notes.append($0) }
        input.onStatus = { _ in }
        input.listenAfterOffers = true
        input.sleep = { duration in
            if duration != .seconds(5) { try await Task.sleep(for: duration) }
        }
        input.show(key, cue: .followUp)
        let result = try XCTUnwrap(mic.completion)
        for _ in 0..<100 where input.state == .listening { await Task.yield() }
        XCTAssertEqual(mic.ends, 1)
        XCTAssertEqual(input.state, .finishing)
        XCTAssertNil(input.status.listenEndsAt)
        XCTAssertTrue(notes.isEmpty)
        result("Yes, but make it Wednesday")
        result("Yes")
        XCTAssertEqual(notes.map(\.intent), [.edit("make it Wednesday")])
        XCTAssertFalse(input.status.listening)
    }

    @MainActor func testHandsFreeWaitsForCueAndDropsReplacedOrCancelledAudio() async throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        for action in ["cancel", "hide", "type", "disable", "stopDrawing", "earlyYes", "stop"] {
            let mic = FakeVoice()
            let input = OfferInput(voice: mic)
            var notes = [Instruction]()
            input.onInstruction = { notes.append($0) }
            input.onStatus = { _ in }
            input.speakOffers = true
            input.listenAfterOffers = true
            input.show(key, cue: .followUp)
            let spoke = try XCTUnwrap(mic.spoken)
            XCTAssertEqual(mic.starts, 0)
            if action == "cancel" { input.cancel() }
            spoke()
            if action == "cancel" {
                XCTAssertEqual(mic.starts, 0)
                continue
            }
            let old = try XCTUnwrap(mic.completion)
            switch action {
            case "hide": input.show(nil)
            case "disable": input.listenAfterOffers = false
            case "stopDrawing": input.onStatus = nil
            case "type": input.type("Why?", for: key)
            case "earlyYes": old("yes")
            default: old("Stop")
            }
            old("Use tomorrow")
            spoke()
            XCTAssertEqual(mic.starts, action == "earlyYes" ? 2 : 1)
            XCTAssertEqual(input.status.listening, action == "earlyYes")
            let expected: [Instruction.Intent] = action == "type" ? [.why] :
                action == "stop" ? [.stop] : []
            XCTAssertEqual(notes.map(\.intent), expected, action)
        }
    }

    @MainActor func testEarlyYesAndKeyUpRequireRealQuietAndRejectLaterCorrections() async throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        var captures = [(OfferInput, FakeVoice)]()
        var delivered = [String: Duration]()
        var corrections: [Instruction.Intent] = []
        var began = [String: ContinuousClock.Instant]()
        for action in ["finalOnly", "earlyFinal", "correction", "noise", "hidden", "disabled", "unsure", "split", "synchronous"] {
            let mic = FakeVoice()
            let input = OfferInput(voice: mic)
            captures.append((input, mic))
            input.onInstruction = { note in
                guard note.intent == .approve else { corrections.append(note.intent); return }
                XCTAssertNil(delivered[action])
                delivered[action] = ContinuousClock.now - began[action]!
            }
            input.onStatus = { _ in }
            input.listenAfterOffers = true
            input.show(key, cue: .followUp)
            if action != "finalOnly" { mic.onPreview?(.partial("Yes")) }
            input.release()
            XCTAssertEqual(mic.ends, 0)
            let old = try XCTUnwrap(mic.completion)
            began[action] = .now
            if action == "synchronous" { mic.immediatePreview = .partial("but wait") }
            old("Yes")
            XCTAssertTrue(mic.active, "Keep listening for a correction")
            XCTAssertNil(input.status.intent)
            old("Yes")
            input.release()
            switch action {
            case "correction":
                mic.onPreview?(.partial("but skip one"))
                mic.completion?("Yes")
            case "split": mic.completion?("but skip the last one")
            case "noise": mic.onPreview?(.level(0.14))
            case "hidden": input.show(nil)
            case "disabled": input.listenAfterOffers = false
            case "unsure": mic.completion?(nil)
            default: break
            }
        }
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertTrue(delivered.isEmpty)
        for _ in 0..<100 where delivered.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(Set(delivered.keys), ["finalOnly", "earlyFinal"])
        XCTAssertEqual(corrections, [.edit("skip the last one")])
        for duration in delivered.values { XCTAssertGreaterThanOrEqual(duration, .milliseconds(1500)) }
        for (input, _) in captures { input.show(nil) }
    }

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
        XCTAssertNil(input.status.listenEndsAt, "Holding the talk key has no offer countdown")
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
        XCTAssertEqual(notes.last?.intent, .approve)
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

    @MainActor func testFirstOfferAsksForAccessOnceAndNeverStartsAudioOnTheReply() async throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        for scenario in ["off", "hidden", "no-cue", "ask"] {
            let mic = FakeVoice()
            mic.allowed = false
            mic.askable = true
            let input = OfferInput(voice: mic)
            input.listenAfterOffers = scenario != "off"
            var seen = [OfferInput.Status]()
            if scenario != "hidden" { input.onStatus = { seen.append($0) } }
            input.show(key, cue: scenario == "no-cue" ? nil : .followUp)
            XCTAssertEqual(mic.asks, scenario == "ask" ? 1 : 0, scenario)
            XCTAssertEqual(mic.starts, 0)
            guard scenario == "ask" else { continue }
            XCTAssertFalse(input.status.micAvailable)
            input.show(key, cue: .followUp)                       // a redraw does not ask again
            XCTAssertEqual(mic.asks, 1)
            mic.allowed = true
            try XCTUnwrap(mic.answer)()
            XCTAssertTrue(input.status.micAvailable, "The chip appears after a yes")
            XCTAssertEqual(seen.last?.micAvailable, true)
            XCTAssertFalse(input.status.listening, "No audio on a permission reply")
            XCTAssertEqual(mic.starts, 0)
            var next = Samples.snapshot(Samples.current)
            next.current?.revision += 1
            input.show(nil)
            input.show(try XCTUnwrap(ReviewTarget(snapshot: next)), cue: .followUp)   // the next offer listens by itself
            XCTAssertTrue(input.status.listening)
            XCTAssertEqual(mic.starts, 1)
        }
        let denied = FakeVoice()
        denied.allowed = false
        let input = OfferInput(voice: denied)
        input.listenAfterOffers = true
        input.onStatus = { _ in }
        input.show(key, cue: .followUp)
        XCTAssertEqual(denied.asks, 0, "After a no, macOS is never asked again")
        XCTAssertFalse(input.status.micAvailable)
    }

    func testWholeYesApprovesWholeNoDeclinesEverythingElseIsAChange() throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        for text in ["Yes", "yes, do it", "Yes do it.", "OK", "Go ahead!", "Yes please"] {
            XCTAssertEqual(Instruction(text, for: key)?.intent, .approve, text)
        }
        for text in ["No", "No, not now.", "not now", "Nope", "Cancel"] {
            XCTAssertEqual(Instruction(text, for: key)?.intent, .stop, text)
        }
        XCTAssertNotEqual(Instruction("Yes?", for: key)?.intent, .approve)
        XCTAssertEqual(Instruction("Yes, but only the first two", for: key)?.intent, .edit("only the first two"))
        XCTAssertEqual(Instruction("Make it Tuesday", for: key)?.intent, .edit("Make it Tuesday"))
        XCTAssertEqual(Instruction("Yes, the other one", for: key)?.intent, .edit("Yes, the other one"))
    }

    @MainActor func testSpokenYesSendsTheYesKeyEventOnlyForTheShownOffer() async throws {
        var sample = Samples.snapshot(Samples.scheduled)
        let key = try XCTUnwrap(ReviewTarget(snapshot: sample))
        let http = FakeHTTP(replies: [])
        let client = FeedClient(port: 8765, http: http)
        let service = ActionService(target: ReminderTarget(store: FakeReminderStore()), book: ReceiptBook(url: nil))
        let acts = Acts()
        let driver = PillDriver(actions: service, stepHold: 0, sleep: { _ in }) { action, _ in
            await acts.add(action)
            return .stale
        }
        driver.send(.feed(sample))
        sample.current?.revision += 1
        let newer = try XCTUnwrap(ReviewTarget(snapshot: sample))
        let early = await driver.respond(to: try XCTUnwrap(Instruction("Yes", for: newer)), via: client)
        XCTAssertEqual(early, .stale, "A yes for another revision approves nothing")
        guard case .offer = driver.machine.phase else { return XCTFail("The offer stays") }
        let yes = await driver.respond(to: try XCTUnwrap(Instruction("Yes, do it", for: key)), via: client)
        XCTAssertEqual(yes, .approve)
        guard case .working = driver.machine.phase else { return XCTFail("Same path as the yes key") }
        let again = await driver.respond(to: try XCTUnwrap(Instruction("Yes", for: key)), via: client)
        XCTAssertEqual(again, .stale)
        for _ in 0..<50 where acts.all.isEmpty { await Task.yield() }
        XCTAssertEqual(acts.all, [.accept])
        XCTAssertTrue(http.requests.isEmpty, "A yes is not a steering note")
    }

    @MainActor func testSpeechRequiresAnExplicitLiveReminderMatchingWhatIsOnScreen() async throws {
        let http = FakeHTTP(replies: [])
        let client = FeedClient(port: 8765, http: http)
        for scenario in ["legacy", "unknown workflow", "unknown action", "expired", "changed date", "send"] {
            let store = FakeReminderStore()
            let service = ActionService(target: ReminderTarget(store: store), book: ReceiptBook(url: nil))
            let driver = PillDriver(actions: service) { _, _ in
                XCTFail("Unexpected approval request")
                return .stale
            }
            var sample = Samples.snapshot(Samples.scheduled)
            let note = try XCTUnwrap(Instruction("Yes", for: XCTUnwrap(ReviewTarget(snapshot: sample))))
            driver.send(.feed(sample))
            switch scenario {
            case "legacy": sample = Samples.snapshot(Samples.current)
            case "unknown workflow": sample = Samples.snapshot(Samples.scheduled.replacingOccurrences(
                of: "invoice-follow-up", with: "transfer"))
            case "unknown action": sample = Samples.snapshot(Samples.scheduled.replacingOccurrences(
                of: "schedule_followup", with: "send_payment"))
            case "expired": sample.current?.expiresInS = 0
            case "changed date": sample.current?.proposal.ghostFields[0].value = "2026-12-15"
            default: sample.current?.proposal.requiresSendConfirmation = true
            }
            driver.send(.feed(sample))
            let answer = await driver.respond(to: note, via: client)
            XCTAssertNotEqual(answer, .approve, scenario)
            if case .working = driver.machine.phase { XCTFail(scenario) }
            XCTAssertEqual(store.createCalls, 0)
        }
        XCTAssertTrue(http.requests.isEmpty)
    }

    @MainActor func testDroppedCorrectionOrTypedTextCannotBecomeSpokenConsent() async throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.scheduled)))
        for preview in ["Yes, but skip one", "No", "Yes?", String(repeating: "a", count: 281)] {
            let mic = FakeVoice()
            let input = OfferInput(voice: mic)
            var notes = [Instruction]()
            input.onInstruction = { notes.append($0) }
            input.show(key)
            input.type("Yes", for: key)
            input.press()
            mic.onPreview?(.partial(preview))
            mic.onPreview?(.partial("Yes"))
            input.release()
            mic.completion?("Yes")
            XCTAssertTrue(notes.isEmpty, preview)
            input.press()
            mic.onPreview?(.partial("Ye"))
            input.release()
            mic.completion?("Yes.")
            XCTAssertEqual(notes.map(\.intent), [.approve])
        }
    }

    @MainActor func testWindowCuttingOffAnUnfinishedAnswerCannotApprove() async throws {
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        input.listenAfterOffers = true
        input.onStatus = { _ in }
        input.onInstruction = { _ in XCTFail("No consent from speech cut off by a timeout") }
        input.sleep = { if $0 != .seconds(5) { try await Task.sleep(for: $0) } }
        input.show(try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.scheduled))), cue: .followUp)
        mic.onPreview?(.partial("Yes"))
        for _ in 0..<100 where input.state == .listening { await Task.yield() }
        XCTAssertEqual(input.state, .finishing)
        mic.completion?("Yes")
        XCTAssertEqual(input.state, .idle)
        XCTAssertNil(input.status.intent)
    }

    @MainActor func testAutomaticListeningIgnoresCasualAcknowledgements() async throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.scheduled)))
        for answer in ["OK", "sure", "yeah", "yep"] {
            let mic = FakeVoice()
            let input = OfferInput(voice: mic)
            input.onInstruction = { _ in XCTFail(answer) }
            input.onStatus = { _ in }
            input.listenAfterOffers = true
            input.show(key, cue: .followUp)
            XCTAssertTrue(mic.active)
            mic.completion?(answer)
            XCTAssertFalse(mic.active)
        }
    }

    @MainActor func testPlainYesActsRightAfterQuietNotAtTheEndOfTheWindow() async throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        var clock = ContinuousClock.now
        input.now = { clock }
        var notes = [Instruction]()
        input.onInstruction = { notes.append($0) }
        input.onStatus = { _ in }
        input.listenAfterOffers = true
        input.show(key, cue: .followUp)
        let stream = try XCTUnwrap(mic.onPreview)
        func at(_ ms: Int, _ preview: VoicePreview) {
            clock += .milliseconds(ms)
            stream(preview)
        }
        at(100, .level(0.004))                   // room
        at(500, .level(0.003))                   // quiet before speaking: nothing said, nothing ends
        XCTAssertTrue(input.status.listening)
        at(100, .level(0.12))                    // speaking
        at(150, .partial("Yes"))
        at(50, .level(0.10))
        at(300, .level(0.004))
        XCTAssertTrue(input.status.listening, "300 ms is a pause, not the end")
        at(250, .level(0.004))
        XCTAssertTrue(input.status.listening)
        at(100, .level(0.004))                   // 650 ms quiet after the last loud level
        XCTAssertTrue(input.status.listening, "Leave room for a correction after yes")
        at(900, .level(0.004))
        XCTAssertEqual(input.state, .finishing)
        XCTAssertEqual(mic.ends, 1)
        XCTAssertFalse(input.status.listening, "The wave goes with the mic")
        mic.completion?("Yes")
        XCTAssertEqual(notes.map(\.intent), [.approve])
        XCTAssertFalse(mic.active)
    }

    @MainActor func testChangesWaitLongerAndAHeldKeyNeverEndsOnQuiet() async throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        for scenario in ["change", "yes-but", "held"] {
            let mic = FakeVoice()
            let input = OfferInput(voice: mic)
            var clock = ContinuousClock.now
            input.now = { clock }
            input.onStatus = { _ in }
            input.listenAfterOffers = true
            if scenario == "held" { input.show(key); input.press() } else { input.show(key, cue: .followUp) }
            let stream = try XCTUnwrap(mic.onPreview)
            stream(.partial(scenario == "change" ? "Only the first" : scenario == "yes-but" ? "Yes, but" : "Yes"))
            clock += .milliseconds(700)
            stream(.level(0.003))
            XCTAssertTrue(input.status.listening, scenario)
            clock += .milliseconds(900)
            stream(.level(0.003))
            XCTAssertEqual(input.status.listening, scenario == "held", scenario)
            XCTAssertEqual(mic.ends, scenario == "held" ? 0 : 1, scenario)
        }
    }

    @MainActor func testEveryPartialReachesThePillWordByWord() async throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        let mic = FakeVoice()
        let input = OfferInput(voice: mic)
        var shown = [String]()
        input.onStatus = { if let heard = $0.heard, shown.last != heard { shown.append(heard) } }
        input.listenAfterOffers = true
        input.show(key, cue: .followUp)
        let stream = try XCTUnwrap(mic.onPreview)
        for words in ["Only", "Only the", "Only the first", "Only the first two"] { stream(.partial(words)) }
        XCTAssertEqual(shown, ["Only", "Only the", "Only the first", "Only the first two"])
        XCTAssertTrue(input.status.listening)
        XCTAssertNil(input.status.intent, "Live words never act")
    }

    /// New work is only ever offered on these words. An offer on the pill keeps the strict rule.
    @MainActor func testUnsureWordsCanStartAnOfferButNeverAnswerOne() async throws {
        let offer = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        for target in [ReviewTarget.open(UUID()), offer] {
            let mic = FakeVoice()
            let input = OfferInput(voice: mic)
            var notes = [Instruction]()
            input.onInstruction = { notes.append($0) }
            input.show(target)
            input.press()
            mic.onPreview?(.partial("Log these"))
            input.release()
            mic.completion?(nil)                  // the recognizer was not sure enough
            XCTAssertEqual(notes.count, target == offer ? 0 : 1)
            XCTAssertEqual(input.state, target == offer ? .unavailable : .idle)
        }
    }

    func testConfidenceCountsOnlyWhenTheRecognizerReportsIt() {
        for invalid in [Double.nan, .infinity, -0.5, 1.01] {
            XCTAssertFalse(TranscriptCheck.accepts([0.9, invalid]))
        }
        XCTAssertTrue(TranscriptCheck.accepts([0, 0, 0]), "On-device finals often report 0: the phrase rules decide")
        XCTAssertTrue(TranscriptCheck.accepts([]))
        XCTAssertTrue(TranscriptCheck.accepts([0.93, 0.8]))
        XCTAssertFalse(TranscriptCheck.accepts([0.93, 0.4]))
        XCTAssertFalse(TranscriptCheck.accepts([0, 0.5]))
    }

    @MainActor func testZeroConfidenceFinalStillNeedsTheStrictPhrase() async throws {
        let key = try XCTUnwrap(ReviewTarget(snapshot: Samples.snapshot(Samples.current)))
        for (final, expected) in [("Yes", Instruction.Intent.approve), ("Yes?", .edit("Yes?")),
                                  ("Yes, but make it Friday", .edit("make it Friday"))] {
            let mic = FakeVoice()
            let input = OfferInput(voice: mic)
            var notes = [Instruction]()
            input.onInstruction = { notes.append($0) }
            input.show(key)
            input.press()
            input.release()
            mic.completion?(final)       // a provider that saw only zero confidences passes the text on
            XCTAssertEqual(notes.map(\.intent), [expected], final)
        }
    }
}

@MainActor private final class Acts {
    var all = [FeedAction]()
    func add(_ action: FeedAction) { all.append(action) }
}

@MainActor private final class FakeVoice: LocalVoice {
    var utterances = [String]()
    var starts = 0
    var failStarts = 0
    var lastCaptureFailure: OfferInput.Diagnostic?
    var active = false
    var ends = 0
    var spoken: (@MainActor @Sendable () -> Void)?
    var allowed = true
    var isAvailable: Bool { allowed }
    var askable = false
    var asks = 0
    var answer: (@MainActor @Sendable () -> Void)?
    var canAskForAccess: Bool { askable }
    func askForAccess(_ done: @escaping @MainActor @Sendable () -> Void) {
        asks += 1
        askable = false
        answer = done
    }
    var onPreview: (@MainActor @Sendable (VoicePreview) -> Void)?
    var completion: (@MainActor @Sendable (String?) -> Void)?
    var immediatePreview: VoicePreview?
    func speak(_ cue: OfferCue) { utterances.append(cue.phrase) }
    func speak(_ cue: OfferCue, finished: @escaping @MainActor @Sendable () -> Void) {
        speak(cue)
        spoken = finished
    }
    func begin(_ result: @escaping @MainActor @Sendable (String?) -> Void) -> Bool {
        guard allowed else { return false }
        if failStarts > 0 { failStarts -= 1; return false }
        active = true
        starts += 1
        completion = result
        if let immediatePreview { onPreview?(immediatePreview) }
        return true
    }
    func end() { ends += 1; active = false }
    func cancel() { completion = nil; active = false }
}
