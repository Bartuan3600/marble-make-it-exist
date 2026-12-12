import XCTest
@testable import PipCore

/// Feed -> pill -> yes -> Reminder, end to end with a fake feed and a fake Reminders store.
@MainActor
final class DriverTests: XCTestCase {
    private var store: FakeReminderStore!
    private var book: ReceiptBook!
    private let offer = Samples.offer

    private func driver(answer: FeedAnswer, log: CallLog) -> PillDriver {
        store = FakeReminderStore()
        book = ReceiptBook(url: nil)
        let service = ActionService(target: ReminderTarget(store: store), book: book)
        let store = self.store!
        // Short waits pass at once; the pill's own timers (hide after Done) never fire in a test.
        return PillDriver(actions: service, stepHold: 0, sleep: { seconds in
            try? await Task.sleep(for: seconds >= 1 ? .seconds(3600) : .milliseconds(1))
        }) { action, offer in
            await log.add("\(action.rawValue) \(offer.offerID) rev \(offer.revision); reminders so far: \(store.createCalls)")
            return answer
        }
    }

    private func settle(_ driver: PillDriver, until done: (PillMachine.Phase) -> Bool) async {
        for _ in 0..<400 where !done(driver.machine.phase) {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func testYesGoesToTheFeedFirstThenOneReminderThenDone() async {
        let log = CallLog()
        let d = driver(answer: Samples.accepted, log: log)
        d.send(.feed(Samples.snapshot(Samples.current)))
        XCTAssertEqual(store.createCalls, 0, "an offer alone never saves anything")
        d.send(.accept)
        d.send(.accept)   // a second key press
        await settle(d) { if case .done = $0 { return true } else { return false } }
        XCTAssertEqual(d.machine.phase, .done("Done: follow-up Mon 14 Dec", undo: offer))
        let calls = await log.all
        XCTAssertEqual(calls, ["accept offer-999cfe87710f rev 1; reminders so far: 0"], "feed first, exactly once")
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertEqual(book.all.map(\.status), [.saved])
        XCTAssertEqual(book.all.first?.forwarded, true)

        d.send(.undo)
        await settle(d) { $0 == .done("Undone. The reminder is gone.", undo: nil) }
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(book.all.map(\.status), [.undone])
    }

    func testSpokenApprovalCreatesOneVerifiedReminderAndUndoRemovesIt() async throws {
        let d = driver(answer: Samples.accepted, log: CallLog())
        let feed = Samples.snapshot(Samples.scheduled)
        d.send(.feed(feed))
        let yes = try XCTUnwrap(Instruction("Yes", for: XCTUnwrap(ReviewTarget(snapshot: feed))))
        let client = FeedClient(port: 8765, http: FakeHTTP(replies: []))
        let first = await d.respond(to: yes, via: client)
        let duplicate = await d.respond(to: yes, via: client)
        XCTAssertEqual(first, .approve)
        XCTAssertEqual(duplicate, .stale)
        await settle(d) { if case .done = $0 { return true } else { return false } }
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertEqual(book.all.map(\.status), [.saved])
        d.send(.undo)
        await settle(d) { $0 == .done("Undone. The reminder is gone.", undo: nil) }
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(book.all.map(\.status), [.undone])
    }

    func testImmediateStopSurvivesASecondAccept() async {
        let d = driver(answer: Samples.accepted, log: CallLog())
        d.send(.feed(Samples.snapshot(Samples.current)))
        d.onChange = { [weak d] previous in
            if case .offer = previous, case .working(_, 1) = d?.machine.phase {
                d?.send(.waveOff)
            }
        }
        d.send(.accept)
        d.send(.accept)
        await settle(d) {
            switch $0 {
            case .failed, .done: return true
            default: return false
            }
        }
        XCTAssertEqual(d.machine.phase, .failed("Stopped before saving."))
        XCTAssertEqual(store.createCalls, 0)
    }

    func testStaleAnswerSavesNothing() async {
        let d = driver(answer: .stale, log: CallLog())
        d.send(.feed(Samples.snapshot(Samples.current)))
        d.send(.accept)
        await settle(d) { if case .failed = $0 { return true } else { return false } }
        XCTAssertEqual(d.machine.phase, .failed("That offer ended. Nothing was saved."))
        XCTAssertEqual(store.createCalls, 0)
        XCTAssertTrue(book.all.isEmpty, "no receipt: nothing happened")
    }

    func testFailedOrUnknownAcknowledgementSavesNothing() async {
        for answer in [FeedAnswer.unknown("HTTP 502"), .unknown("timeout"), .unknown("no connection")] {
            let d = driver(answer: answer, log: CallLog())
            d.send(.feed(Samples.snapshot(Samples.current)))
            d.send(.accept)
            await settle(d) { if case .failed = $0 { return true } else { return false } }
            XCTAssertEqual(d.machine.phase, .failed("Etc. could not confirm the offer. Nothing was saved."))
            XCTAssertEqual(store.createCalls, 0, "\(answer)")
        }
    }

    func testOnlyTheReviewedOfferCanSave() async {
        for answer in [FeedAnswer.recorded,
                       .accepted(offerID: "other", proposalID: offer.proposalID, caseID: offer.caseID),
                       .accepted(offerID: offer.offerID, proposalID: "other", caseID: offer.caseID),
                       .accepted(offerID: offer.offerID, proposalID: offer.proposalID, caseID: "INV-999")] {
            let d = driver(answer: answer, log: CallLog())
            d.send(.feed(Samples.snapshot(Samples.current)))
            d.send(.accept)
            await settle(d) { if case .failed = $0 { return true } else { return false } }
            XCTAssertEqual(store.createCalls, 0)
            XCTAssertTrue(book.all.isEmpty)
        }
    }

    func testWaveOffTellsTheFeedAndSavesNothing() async {
        let log = CallLog()
        let d = driver(answer: Samples.accepted, log: log)
        d.send(.feed(Samples.snapshot(Samples.current)))
        d.send(.waveOff)
        XCTAssertEqual(d.machine.phase, .watching)
        try? await Task.sleep(for: .milliseconds(50))
        let calls = await log.all
        XCTAssertEqual(calls, ["dismiss offer-999cfe87710f rev 1; reminders so far: 0"])
        XCTAssertEqual(store.createCalls, 0)
    }

    func testDemoOfferNeverTouchesTheFeedAndSavesOnlyAfterYes() async {
        let log = CallLog()
        let d = driver(answer: .stale, log: log)   // the feed would refuse: it must not even be asked
        let demo = PillOffer.demo(today: DayDate(iso: "2026-12-12")!)
        d.send(.demo(demo))
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(store.createCalls, 0, "showing the demo offer saves nothing")
        d.send(.accept)
        await settle(d) { if case .done = $0 { return true } else { return false } }
        let calls = await log.all
        XCTAssertEqual(calls, [])
        XCTAssertEqual(store.createCalls, 1)
        XCTAssertEqual(book.all.first?.demo, true, "History marks it as a demo")
    }
}

actor CallLog {
    private(set) var all: [String] = []
    func add(_ line: String) { all.append(line) }
}

final class BackendTests: XCTestCase {
    func testCheckOutputParsing() {
        XCTAssertEqual(PermissionCheck.parse(Samples.checkAllowed),
                       PermissionCheck(accessibility: true, responsibleApp: "/Users/someone/Projects/repo/desktop-native/dist/Etc.app"))
        XCTAssertEqual(PermissionCheck.parse(Samples.checkDenied).accessibility, false)
        XCTAssertNil(PermissionCheck.parse("").accessibility, "no line: Pip does not know, and does not assume yes")
        XCTAssertNil(PermissionCheck.parse("Traceback (most recent call last):").accessibility)
    }

    func testChildEnvironmentIsLocalOnlyAndCarriesNoKeys() {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/pip-test/Pip"))
        let plan = BackendPlan(repo: URL(fileURLWithPath: "/repo"), apiPort: 8000, feedPort: 8765, apps: "Mail",
                               paths: paths, today: "2026-12-07")
        let env = plan.environment
        XCTAssertEqual(env["MOCK_MODE"], "true")
        XCTAssertEqual(env["PYTHONNOUSERSITE"], "1")
        XCTAssertEqual(env["PIP_DIARY_PATH"], "/tmp/pip-test/Pip/diary.sqlite")
        XCTAssertEqual(env["PIP_LEARNED_PATH"], "/tmp/pip-test/Pip/learned.json")
        XCTAssertEqual(env["PIP_TODAY"], "2026-12-07")
        XCTAssertEqual(env["API_PORT"], "8000")
        XCTAssertEqual(env["PORT_OFFSET"], "0")
        for key in env.keys {
            XCTAssertFalse(key.contains("KEY") || key.contains("TOKEN") || key.contains("SECRET") || key.hasPrefix("OPENAI")
                           || key.hasPrefix("LANGFUSE"), key)
        }
        XCTAssertEqual(plan.serverArguments, ["-m", "backend.api.server"])
        XCTAssertEqual(plan.watcherArguments, ["-m", "backend.watch", "--on", "--apps", "Mail", "--no-screenshots",
                                               "--feed-port", "8765", "--api", "http://127.0.0.1:8000"])
        XCTAssertNil(BackendPlan(repo: URL(fileURLWithPath: "/repo"), apiPort: 1, feedPort: 2, apps: "Mail",
                                 paths: paths).environment["PIP_TODAY"])
    }

    func testWatchAllIsExplicitAndKeepsTheCustomList() {
        let defaults = BackendPlan.cleanApps(BackendPlan.defaultApps).split(separator: ",").map(String.init)
        for app in ["Mail", "Preview", "Vorschau", "Numbers", "Microsoft Excel", "Microsoft Word",
                    "Pages", "Safari", "Google Chrome", "TextEdit"] {
            XCTAssertTrue(defaults.contains(app))
        }
        let root = URL(fileURLWithPath: "/tmp/test")
        var plan = BackendPlan(repo: root, apiPort: 8000, feedPort: 8765, apps: "Mail", paths: AppPaths(root: root))
        let limited = plan.watcherArguments
        XCTAssertFalse(limited.contains("--all-apps"))
        XCTAssertEqual(BackendPlan.cleanApps("*"), "")
        XCTAssertEqual(BackendPlan.uniqueApps(["Vorschau", "Preview", "Mail", "mail"]), ["Vorschau", "Mail"])
        plan.watchAllApps = true
        XCTAssertTrue(plan.watcherArguments.contains("--all-apps"))
        XCTAssertTrue(plan.watcherArguments.contains("--no-screenshots"))
        plan.watchAllApps = false
        XCTAssertEqual(plan.watcherArguments, limited)
    }

    func testCleaning() {
        XCTAssertEqual(BackendPlan.cleanApps(" Mail , Safari,,Numbers "), "Mail,Safari,Numbers")
        XCTAssertEqual(BackendPlan.cleanApps("Mail; rm -rf ~"), "")
        XCTAssertEqual(BackendPlan.cleanApps("Mail,--dry-run=x"), "Mail")
        XCTAssertEqual(BackendPlan.cleanToday("2026-12-07"), "2026-12-07")
        XCTAssertNil(BackendPlan.cleanToday("tomorrow"))
        XCTAssertNil(BackendPlan.cleanToday(nil))
    }

    func testRepoIsFoundByWalkingUpFromTheBundleOrByEnvOrByStoredPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pip-repo-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("backend/api"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("backend/watch"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("desktop-native/dist/Etc.app"), withIntermediateDirectories: true)
        XCTAssertTrue(fm.createFile(atPath: root.appendingPathComponent("backend/api/server.py").path, contents: nil))
        XCTAssertTrue(fm.createFile(atPath: root.appendingPathComponent("backend/watch/__main__.py").path, contents: nil))
        let bundle = root.appendingPathComponent("desktop-native/dist/Etc.app")
        XCTAssertEqual(RepoLocator.find(env: [:], stored: nil, bundle: bundle)?.path, root.path)
        let elsewhere = URL(fileURLWithPath: "/Applications/Etc.app")
        XCTAssertNil(RepoLocator.find(env: [:], stored: nil, bundle: elsewhere))
        XCTAssertEqual(RepoLocator.find(env: ["PIP_REPO_ROOT": root.path], stored: nil, bundle: elsewhere)?.path, root.path)
        XCTAssertEqual(RepoLocator.find(env: [:], stored: root.path, bundle: elsewhere)?.path, root.path)
        XCTAssertNil(RepoLocator.find(env: ["PIP_REPO_ROOT": "/nope"], stored: "/also/nope", bundle: elsewhere))
    }

    func testAnAppWithItsOwnEngineAndPythonNeedsNoProjectFolder() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("etc-\(UUID().uuidString)/Etc.app")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let fm = FileManager.default
        XCTAssertEqual(RepoLocator.python(in: app), "/usr/bin/python3")
        for file in ["engine/backend/api/server.py", "engine/backend/watch/__main__.py", "python/bin/python3"] {
            let url = app.appendingPathComponent("Contents/Resources/" + file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            XCTAssertTrue(fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o755]))
        }
        XCTAssertEqual(RepoLocator.find(env: [:], stored: nil, bundle: app)?.lastPathComponent, "engine")
        XCTAssertEqual(RepoLocator.python(in: app), app.appendingPathComponent("Contents/Resources/python/bin/python3").path)
    }

    func testPortPickerAvoidsATakenPort() throws {
        let first = try XCTUnwrap(PortPicker.pick(preferred: 0))
        XCTAssertGreaterThan(first, 0)
        // Hold a port, then ask for it.
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        XCTAssertEqual(withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, len) } }, 0)
        XCTAssertEqual(listen(fd, 1), 0)
        XCTAssertEqual(withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }, 0)
        let taken = Int(in_port_t(bigEndian: addr.sin_port))
        XCTAssertFalse(PortPicker.isFree(taken))
        let picked = try XCTUnwrap(PortPicker.pick(preferred: taken))
        XCTAssertNotEqual(picked, taken)
    }

    func testAppFolderIsPrivate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pip-paths-\(UUID().uuidString)/Pip")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let paths = AppPaths(root: root)
        try paths.prepare()
        XCTAssertTrue(FileManager.default.createFile(atPath: paths.diary.path, contents: Data(),
                                                     attributes: [.posixPermissions: 0o644]))
        try paths.prepare()
        func mode(_ url: URL) -> Int? { try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
        XCTAssertEqual(mode(root), 0o700)
        XCTAssertEqual(mode(paths.logs), 0o700)
        XCTAssertEqual(mode(paths.diary), 0o600)
    }
}
