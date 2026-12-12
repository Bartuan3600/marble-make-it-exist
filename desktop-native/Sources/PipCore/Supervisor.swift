import Foundation

/// Honest state of the local helper processes. The window shows this; the pill never fakes around it.
public enum BackendStatus: Equatable, Sendable {
    case off                                  // never started
    case paused                               // the person turned watching off
    case starting
    case watching(apps: String)               // server and watcher both run
    case needsAccessibility(app: String)      // server runs; the watcher cannot read windows yet
    case noRepo                               // the repo with backend/ was not found
    case serverStopped(code: Int32)           // the API process ended on its own
    case watcherStopped(code: Int32)
    case failed(String)

    public var isRunning: Bool {
        switch self {
        case .watching, .needsAccessibility: return true
        default: return false
        }
    }
}

/// When a helper ends on its own, start it again soon, but never in a loop: a few times, each
/// after a longer wait, then the window says so and waits for the person.
public struct RestartPolicy: Equatable, Sendable {
    public static let waits: [TimeInterval] = [1, 5, 20]
    public static let window: TimeInterval = 600
    private var restarts: [Date] = []

    public init() {}

    /// Seconds to wait before the next restart; nil: enough, stay stopped.
    public mutating func next(at now: Date) -> TimeInterval? {
        restarts.removeAll { now.timeIntervalSince($0) >= Self.window }
        guard restarts.count < Self.waits.count else { return nil }
        defer { restarts.append(now) }
        return Self.waits[restarts.count]
    }
}

/// Starts and stops the two python3 children: the local API and the watcher.
/// Not thread-safe by itself: call it from the main actor.
@MainActor
public final class BackendSupervisor {
    public private(set) var status: BackendStatus = .off { didSet { if status != oldValue { onChange?() } } }
    public private(set) var plan: BackendPlan?
    public private(set) var check: PermissionCheck?
    public var onChange: (() -> Void)?
    /// Read at the next `start`, which restarts the API when this changed.
    public var models = ModelAccess.rulesOnly
    private var running = ModelAccess.rulesOnly

    // Pip runs one pair of local helpers. History Undo also uses this API while watching is paused.
    static private(set) var reminderAPI: NativeReminderAPI?
    private var launchAPI: NativeReminderAPI?
    private let paths: AppPaths
    private var server: Process?
    private var watcher: Process?
    private var generation = 0
    private var recheck: Task<Void, Never>?
    private var restarts = RestartPolicy()
    private let python: String

    public init(paths: AppPaths, python: String = "/usr/bin/python3") {
        self.paths = paths
        self.python = python
    }

    public var apiPort: Int? { server?.isRunning == true ? plan?.apiPort : nil }
    public var feedPort: Int? { watcher?.isRunning == true ? plan?.feedPort : nil }
    /// The running helpers, asked with this launch's token.
    public var localAPI: LocalAPI? { apiPort.map { LocalAPI(port: $0, token: launchAPI?.token) } }
    public var feed: FeedClient? { feedPort.map { FeedClient(port: $0, token: launchAPI?.token) } }

    /// Starts the server (if it is not running) and the watcher. Safe to call again.
    public func start(repo: URL?, apps: String, today: String?) async {
        generation += 1
        let run = generation
        recheck?.cancel()
        stopWatcher()
        guard let repo else {
            stopServer()
            status = .noRepo
            return
        }
        status = .starting
        do {
            try paths.prepare()
        } catch {
            stopServer()
            status = .failed("Etc. could not create its data folder.")
            return
        }
        let apps = BackendPlan.cleanApps(apps)
        guard !apps.isEmpty else {
            stopServer()
            status = .failed("No app is allowed, so there is nothing to watch.")
            return
        }

        // The API outlives changes to the watched apps. Store the new selection before
        // the first await, including while waiting for Accessibility.
        self.plan?.apps = apps
        // The API: keep a running one (same repo, same date), else start it on a free port.
        if server?.isRunning != true || plan?.repo != repo || plan?.today != today || running != models {
            stopServer()
            cleanUpOrphans()
            guard let apiPort = PortPicker.pick(preferred: BackendPlan.defaultAPIPort) else {
                status = .failed("No free port for the local brain.")
                return
            }
            let next = BackendPlan(python: python, repo: repo, apiPort: apiPort, feedPort: 0, apps: apps, paths: paths, today: today)
            guard FileManager.default.isExecutableFile(atPath: next.python) else {
                status = .failed("python3 was not found at \(next.python).")
                return
            }
            plan = next
            running = models
            launchAPI = NativeReminderAPI(port: apiPort)
            do {
                server = try launch(next, arguments: next.serverArguments, extra: running.serverEnvironment, log: "server.log") { [weak self] pid, code in
                    guard let self, self.server?.processIdentifier == pid, let current = self.plan else { return }
                    Self.reminderAPI = nil
                    guard self.status != .paused else { return }
                    self.generation += 1   // invalidate an in-flight permission check or watcher exit
                    self.recheck?.cancel()
                    self.stopWatcher()
                    self.status = .serverStopped(code: code)
                    self.restartSoon(repo: current.repo, apps: current.apps, today: current.today)
                }
            } catch {
                status = .failed("The local brain did not start.")
                return
            }
            writePids()
            let api = LocalAPI(port: apiPort, token: launchAPI?.token)
            var up = false
            for _ in 0..<60 where !up {            // up to 15 s
                try? await Task.sleep(for: .milliseconds(250))
                guard generation == run else { return }
                if server?.isRunning != true { return }   // the termination handler set the status
                up = await api.healthy()
            }
            guard generation == run else { return }
            guard up else {
                stopServer()
                status = .failed("The local brain did not answer.")
                return
            }
            let local = await api.mockMode()
            guard generation == run else { return }
            guard local == true else {   // local decisions only, or nothing
                stopServer()
                status = .failed("The local brain is not in local-only mode, so Etc. stopped it.")
                return
            }
        }
        guard generation == run, var plan else { return }

        guard let bridge = launchAPI else {
            stopServer()
            status = .failed("Could not start the Reminder connection.")
            return
        }
        let ready = await bridge.ready()
        guard generation == run else { return }
        guard ready, server?.isRunning == true else {
            stopServer()
            status = .failed("Etc. needs a local backend with verified Reminders.")
            return
        }
        Self.reminderAPI = bridge

        // Accessibility: ask the watcher itself, as a child of this app (macOS charges this app).
        let found = await runCheck(plan)
        guard generation == run else { return }
        check = found
        if found.accessibility != true {
            status = .needsAccessibility(app: found.responsibleApp)
            recheck = Task { [weak self] in          // look again quietly; start watching once allowed
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(4))
                    guard let self, !Task.isCancelled, self.generation == run else { return }
                    if await self.runCheck(plan).accessibility == true, self.generation == run {
                        self.recheck = nil   // start() cancels recheck, and a cancelled task cannot reach the API
                        await self.start(repo: repo, apps: apps, today: today)
                        return
                    }
                }
            }
            return
        }

        guard let feedPort = PortPicker.pick(preferred: BackendPlan.defaultFeedPort, avoiding: [plan.apiPort]) else {
            status = .failed("No free port for the offer feed.")
            return
        }
        plan.feedPort = feedPort
        self.plan = plan
        do {
            watcher = try launch(plan, arguments: plan.watcherArguments, extra: running.watcherEnvironment, log: "watcher.log") { [weak self] _, code in
                guard let self, self.generation == run, self.status != .paused else { return }
                self.status = .watcherStopped(code: code)
                self.restartSoon(repo: repo, apps: apps, today: today)
            }
        } catch {
            status = .failed("The watcher did not start.")
            return
        }
        writePids()
        status = .watching(apps: apps.replacingOccurrences(of: ",", with: ", "))
    }

    /// Any start, pause or quit in the meantime wins (it changes the generation).
    private func restartSoon(repo: URL, apps: String, today: String?) {
        guard let wait = restarts.next(at: Date()) else { return }
        let run = generation
        recheck?.cancel()
        recheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled, self.generation == run else { return }
            self.recheck = nil   // start() cancels recheck: that must not be this task
            await self.start(repo: repo, apps: apps, today: today)
        }
    }

    /// Watching off: the watcher stops (no feed, no offers). The API stays for the Routines tab.
    public func pause() {
        generation += 1
        recheck?.cancel()
        status = .paused
        stopWatcher()
    }

    /// Quit: both children end. Call before the app exits.
    public func shutdown() {
        generation += 1
        recheck?.cancel()
        if status != .off { status = .paused }
        stopWatcher()
        stopServer()
        try? FileManager.default.removeItem(at: paths.pids)
    }

    // MARK: Children

    private func launch(_ plan: BackendPlan, arguments: [String], extra: [String: String], log name: String,
                        onExit: @escaping @MainActor (Int32, Int32) -> Void) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: plan.python)
        process.arguments = arguments
        process.currentDirectoryURL = plan.repo
        guard let launchAPI else { throw URLError(.cannotConnectToHost) }
        process.environment = launchAPI.environment(for: plan).merging(extra) { $1 }
        let logURL = paths.logs.appendingPathComponent(name)
        let earlier = paths.logs.appendingPathComponent("previous-" + name)   // why the last run ended
        try? FileManager.default.removeItem(at: earlier)
        try? FileManager.default.moveItem(at: logURL, to: earlier)
        FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try FileHandle(forWritingTo: logURL)   // ids, states and lengths only (the watcher's rule)
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { ended in
            try? handle.close()
            let pid = ended.processIdentifier
            let code = ended.terminationStatus
            Task { @MainActor in onExit(pid, code) }
        }
        try process.run()
        return process
    }

    private func runCheck(_ plan: BackendPlan) async -> PermissionCheck {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: plan.python)
        process.arguments = plan.checkArguments
        process.currentDirectoryURL = plan.repo
        process.environment = plan.environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        return await withCheckedContinuation { done in
            process.terminationHandler = { _ in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                done.resume(returning: PermissionCheck.parse(String(decoding: data, as: UTF8.self)))
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(returning: PermissionCheck(accessibility: nil, responsibleApp: ""))
            }
        }
    }

    private func stopWatcher() {
        end(watcher)
        watcher = nil
    }

    private func stopServer() {
        Self.reminderAPI = nil
        launchAPI = nil
        end(server)
        server = nil
    }

    /// SIGTERM (the watcher closes its feed and ends its offers), then SIGKILL if it hangs.
    private func end(_ process: Process?) {
        guard let process, process.isRunning else { return }
        process.terminationHandler = nil
        process.terminate()
        ended.append(process)
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    /// Blocks until both children are gone (at most ~3 s). For the last moment before exit.
    public func waitForChildren() {
        for process in [watcher, server].compactMap({ $0 }) + ended {
            let deadline = Date().addingTimeInterval(3)
            while process.isRunning, Date() < deadline { usleep(50_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
    private var ended: [Process] = []

    // MARK: Leftovers from a crash

    private func writePids() {
        let lines = [server, watcher].compactMap { $0 }.filter(\.isRunning).map { String($0.processIdentifier) }
        try? lines.joined(separator: "\n").write(to: paths.pids, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.pids.path)
    }

    /// If Pip crashed, its two children may still run. End exactly those: the pid must be in our
    /// pid file AND still be one of our python commands. Nothing else is ever stopped.
    private func cleanUpOrphans() {
        guard let text = try? String(contentsOf: paths.pids, encoding: .utf8) else { return }
        for pid in text.split(whereSeparator: \.isNewline).compactMap({ Int32($0) }) where pid > 1 {
            let ps = Process()
            ps.executableURL = URL(fileURLWithPath: "/bin/ps")
            ps.arguments = ["-p", String(pid), "-o", "command="]
            let pipe = Pipe()
            ps.standardOutput = pipe
            ps.standardError = FileHandle.nullDevice
            guard (try? ps.run()) != nil else { continue }
            ps.waitUntilExit()
            let command = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if command.contains("-m backend.api.server") || command.contains("-m backend.watch") {
                kill(pid, SIGTERM)
            }
        }
        try? FileManager.default.removeItem(at: paths.pids)
    }
}
