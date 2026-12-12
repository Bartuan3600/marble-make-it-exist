import XCTest
@testable import PipCore

/// The real supervisor and the real local API. Only the window reader is a stand-in, so nothing on screen is read.
@MainActor
final class SupervisorTests: XCTestCase {
    private var folder: URL!
    private var supervisor: BackendSupervisor!
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("etc-supervisor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let python = folder.appendingPathComponent("python3")
        let allowed = folder.appendingPathComponent("allowed").path
        try """
        #!/bin/sh
        case "$*" in *--check*) who=check ;; *backend.watch*) who=watcher ;; *) who=server ;; esac
        env > "\(folder.path)/env-$who"
        export PIP_LLM_MODE=mock
        case "$*" in
            *--check*) if [ -f "\(allowed)" ]; then echo "Accessibility: usable"; else echo "Accessibility: NOT usable"; fi ;;
            *backend.watch*) exec sleep 600 ;;
            *) exec /usr/bin/python3 "$@" ;;
        esac
        """.write(to: python, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
        supervisor = BackendSupervisor(paths: AppPaths(root: folder.appendingPathComponent("data")), python: python.path)
    }

    override func tearDown() async throws {
        supervisor.shutdown()
        supervisor.waitForChildren()
        try? FileManager.default.removeItem(at: folder)
    }

    private func allow() { FileManager.default.createFile(atPath: folder.appendingPathComponent("allowed").path, contents: nil) }

    private func wait(_ seconds: Double, for done: @escaping (BackendStatus) -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(supervisor.status), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func pids() throws -> [Int32] {
        try String(contentsOf: folder.appendingPathComponent("data/backend.pids"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).compactMap { Int32($0) }
    }

    func testWatchingStartsByItselfOnceAccessibilityIsAllowed() async {
        await supervisor.start(repo: repo, apps: "Mail", today: nil)
        XCTAssertEqual(supervisor.status, .needsAccessibility(app: ""))
        allow()
        await wait(15) { $0 != .needsAccessibility(app: "") && $0 != .starting }
        XCTAssertEqual(supervisor.status, .watching(apps: "Mail"))
    }

    func testACrashedHelperComesBackAndItsLogIsKept() async throws {
        allow()
        await supervisor.start(repo: repo, apps: "Mail", today: nil)
        XCTAssertEqual(supervisor.status, .watching(apps: "Mail"))
        let first = try pids()
        kill(first[0], SIGKILL)
        await wait(5) { $0 != .watching(apps: "Mail") }
        XCTAssertEqual(supervisor.status, .serverStopped(code: SIGKILL))
        await wait(15) { $0 == .watching(apps: "Mail") }
        XCTAssertEqual(supervisor.status, .watching(apps: "Mail"))
        XCTAssertNotEqual(try pids()[0], first[0])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("data/logs/previous-server.log").path))
    }

    /// The real API refuses other programs on this Mac, and the app still gets through after a crash.
    func testOnlyTheAppMayAskTheApiAlsoAfterARestart() async throws {
        func status(_ path: String, _ method: String = "GET") async throws -> Int {
            let port = try XCTUnwrap(supervisor.apiPort)
            var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/api/v1/\(path)")))
            request.httpMethod = method
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if method == "POST" { request.httpBody = Data("{}".utf8) }
            return try await URLSessionTransport().send(request).status
        }
        allow()
        await supervisor.start(repo: repo, apps: "Mail", today: nil)
        for round in 1...2 {
            XCTAssertEqual(supervisor.status, .watching(apps: "Mail"))
            for path in ["assist/table", "prepare", "notice", "llm/mode"] {
                let code = try await status(path, "POST")
                XCTAssertEqual(code, 403, "\(path), round \(round)")
            }
            let routines = try await status("routines"), health = try await status("health")
            XCTAssertEqual([routines, health], [403, 200])
            let cards = try await XCTUnwrap(supervisor.localAPI).routines()
            XCTAssertFalse(cards.isEmpty)
            guard round == 1 else { return }
            kill(try pids()[0], SIGKILL)
            await wait(5) { $0 != .watching(apps: "Mail") }
            await wait(15) { $0 == .watching(apps: "Mail") }
        }
    }

    func testPauseBeatsAPendingRestart() async throws {
        allow()
        await supervisor.start(repo: repo, apps: "Mail", today: nil)
        kill(try pids()[1], SIGKILL)
        await wait(5) { $0 != .watching(apps: "Mail") }
        supervisor.pause()
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(supervisor.status, .paused)
    }

    func testServerCrashRespectsChangedAppsWhileWaitingForAccessibility() async throws {
        await supervisor.start(repo: repo, apps: "Mail", today: nil)
        let server = try XCTUnwrap(try pids().first)
        await supervisor.start(repo: repo, apps: "Notes", today: nil)
        XCTAssertEqual(supervisor.status, .needsAccessibility(app: ""))
        XCTAssertEqual(try pids().first, server)
        XCTAssertEqual(supervisor.plan?.apps, "Notes")
        allow()
        XCTAssertEqual(kill(server, SIGKILL), 0)
        await wait(15) { status in
            if case .watching = status { return true }
            return false
        }
        XCTAssertEqual(supervisor.status, .watching(apps: "Notes"))
        XCTAssertNotEqual(try pids().first, server)
        let watcher = try XCTUnwrap(supervisor.plan?.watcherArguments)
        XCTAssertTrue(watcher.contains("Notes"))
        XCTAssertFalse(watcher.contains("Mail"))
    }

    func testOnlyTheApiGetsTheKeyAndTheSwitchRestartsIt() async throws {
        func sees(_ who: String, _ text: String) throws -> Bool {
            usleep(400_000)   // a helper that was just launched writes its environment first
            return try String(contentsOf: folder.appendingPathComponent("env-" + who), encoding: .utf8).contains(text)
        }
        allow()
        await supervisor.start(repo: repo, apps: "Mail", today: nil)
        let before = try pids()[0]
        XCTAssertFalse(try sees("server", "OPENAI"))
        XCTAssertFalse(try sees("watcher", "PIP_READ_AHEAD"))
        supervisor.models = ModelAccess(key: "sk-test-0123456789abcdef")
        await supervisor.start(repo: repo, apps: "Mail", today: nil)
        XCTAssertEqual(supervisor.status, .watching(apps: "Mail"))
        XCTAssertNotEqual(try pids()[0], before)
        XCTAssertTrue(try sees("server", "OPENAI_API_KEY=sk-test-0123456789abcdef"))
        XCTAssertTrue(try sees("watcher", "PIP_READ_AHEAD=1"))
        for who in ["watcher", "check"] { XCTAssertFalse(try sees(who, "sk-test"), who) }
        supervisor.models = .rulesOnly
        await supervisor.start(repo: repo, apps: "Mail", today: nil)
        XCTAssertFalse(try sees("server", "sk-test"))
    }

    func testRestartsAreFewAndSpacedOut() {
        var policy = RestartPolicy()
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertEqual((0..<4).map { policy.next(at: now.addingTimeInterval(Double($0))) }, [1, 5, 20, nil])
        XCTAssertEqual(policy.next(at: now.addingTimeInterval(RestartPolicy.window + 10)), 1)
    }
}
