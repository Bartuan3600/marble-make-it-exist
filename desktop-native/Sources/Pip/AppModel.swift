import AppKit
import ApplicationServices
import PipCore
import SwiftUI

/// A plain log of states and ids (never mail text): ~/Library/Application Support/Pip/logs/pip.log
enum Log {
    private static let queue = DispatchQueue(label: "pip.log")
    private static var handle: FileHandle?

    static func open(_ paths: AppPaths) {
        let url = paths.logs.appendingPathComponent("pip.log")
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        handle = try? FileHandle(forWritingTo: url)
    }

    static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        queue.async {
            try? handle?.write(contentsOf: Data("\(stamp) \(line)\n".utf8))
        }
    }
}

enum Tab: String, CaseIterable, Identifiable {
    case today = "Today", routines = "Routines", history = "History", settings = "Settings"
    var id: String { rawValue }
}

/// Everything the window, the menu-bar item and the pill share. Lives on the main actor.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    // What the views read
    var tab: Tab = .today
    var backend: BackendStatus = .off
    var feed: FeedSnapshot?
    var receipts: [Receipt] = []
    var receiptsProblem: String?
    var reminders: ActionAccess = .notAsked
    var routines: [RoutineCard] = []
    var learned: [LearnedItem] = []
    var routinesLoaded = false
    var keyFailures: [String] = []
    var historyNote: String?
    var watching: Bool {
        didSet {
            guard watching != oldValue else { return }
            UserDefaults.standard.set(watching, forKey: "watching")
            watching ? startBackend() : pauseBackend()
            watching ? pill.greet() : pill.sayGoodbye()
        }
    }
    var watchedApps: String

    let demoMode: Bool
    let paths = AppPaths()
    let today: String?   // PIP_TODAY passed through to the server, if set

    @ObservationIgnored private var supervisor: BackendSupervisor!
    @ObservationIgnored private var driver: PillDriver!
    @ObservationIgnored private var actions: ActionService!
    @ObservationIgnored private var book: ReceiptBook!
    @ObservationIgnored private let store = EventKitReminderStore()
    @ObservationIgnored private let pill = PillController()
    @ObservationIgnored private let hotKeys = HotKeys()
    @ObservationIgnored private var follower: FeedFollower?
    @ObservationIgnored private var feedClient: FeedClient?
    @ObservationIgnored private var followedPort: Int?
    @ObservationIgnored private var demoSerial = 0
    @ObservationIgnored private var started = false

    private init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["watching": true, "watchedApps": BackendPlan.defaultApps])
        watching = defaults.bool(forKey: "watching")
        watchedApps = defaults.string(forKey: "watchedApps") ?? BackendPlan.defaultApps
        demoMode = CommandLine.arguments.contains("--demo-offer")
        today = BackendPlan.cleanToday(ProcessInfo.processInfo.environment["PIP_TODAY"])
    }

    // MARK: Start and stop

    func start() {
        guard !started else { return }
        started = true
        umask(0o077)                              // everything Pip and its children create is private
        try? paths.prepare()
        Log.open(paths)
        Log.write("start demo=\(demoMode) today=\(today ?? "-")")

        book = ReceiptBook(url: paths.receipts)
        receiptsProblem = book.loadProblem
        actions = ActionService(target: ReminderTarget(store: store), book: book)
        driver = PillDriver(actions: actions) { [weak self] action, offer in
            guard let client = await self?.feedClient else { return .unknown("no feed") }
            return await client.act(action, offerID: offer.offerID, revision: offer.revision)
        }
        driver.onChange = { [weak self] before in self?.pillChanged(from: before) }
        driver.onReceipt = { [weak self] in self?.refreshReceipts() }
        pill.scene.onAccept = { [weak self] in self?.driver.send(.accept) }
        pill.scene.onWaveOff = { [weak self] in self?.driver.send(.waveOff) }
        pill.scene.onUndo = { [weak self] in self?.driver.send(.undo) }
        pill.onHover = { [weak self] inside in self?.driver.send(.hover(inside)) }
        hotKeys.onKey = { [weak self] key, pressed in
            guard pressed, let self else { return }
            Log.write("key \(key)")
            switch key {
            case .yes: self.driver.send(.accept)
            case .waveOff: self.driver.send(.waveOff)
            case .why: self.driver.send(.toggleWhy)
            }
        }

        supervisor = BackendSupervisor(paths: paths)
        supervisor.onChange = { [weak self] in self?.backendChanged() }
        refreshReceipts()
        refreshAccess()
        watching ? startBackend() : pauseBackend()

        if demoMode {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.showDemoOffer() }
        }
    }

    /// Quit: hide the pill, drop the keys, end both children.
    func shutdown() {
        guard started else { return }
        Log.write("quit")
        hotKeys.deactivate()
        follower?.stop()
        supervisor.shutdown()
        supervisor.waitForChildren()
    }

    // MARK: Backend

    var repoRoot: URL? {
        RepoLocator.find(env: ProcessInfo.processInfo.environment,
                         stored: UserDefaults.standard.string(forKey: RepoLocator.defaultsKey),
                         bundle: Bundle.main.bundleURL)
    }

    func startBackend() {
        let repo = repoRoot
        let apps = watchedApps
        Task { await supervisor.start(repo: repo, apps: apps, today: today) }
    }

    private func pauseBackend() {
        supervisor.pause()
    }

    func setWatchedApps(_ text: String) {
        let clean = BackendPlan.cleanApps(text)
        guard !clean.isEmpty, clean != watchedApps else { return }
        watchedApps = clean
        UserDefaults.standard.set(clean, forKey: "watchedApps")
        if watching { startBackend() }   // changing the list restarts the watcher
    }

    func chooseRepo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the project folder that contains backend/"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: RepoLocator.defaultsKey)
        if watching { startBackend() }
    }

    private func backendChanged() {
        backend = supervisor.status
        Log.write("backend \(backend)")
        let port = supervisor.feedPort
        if port != followedPort {
            followedPort = port
            follower?.stop()
            follower = nil
            feedClient = nil
            feed = nil
            driver.send(.feed(nil))               // no feed: never a stale or fake offer
            if let port {
                let client = FeedClient(port: port)
                feedClient = client
                let follower = FeedFollower(client: client)
                follower.start { [weak self] snapshot in
                    await MainActor.run {
                        guard let self, self.followedPort == port else { return }
                        self.feed = snapshot
                        self.driver.send(.feed(snapshot))
                    }
                }
                self.follower = follower
            }
        }
        if backend.isRunning { Task { await loadRoutines() } }
    }

    func loadRoutines() async {
        guard let port = supervisor.apiPort else {
            routinesLoaded = false
            return
        }
        let api = LocalAPI(port: port)
        guard let cards = try? await api.routines() else {
            routinesLoaded = false
            return
        }
        routines = cards
        learned = (try? await api.learned()) ?? []
        routinesLoaded = true
    }

    // MARK: Pill

    private func pillChanged(from before: PillMachine.Phase) {
        let machine = driver.machine
        guard machine.phase != before || pill.scene.face != machine.face else { return }
        if machine.phase != before { Log.write("pill \(Self.name(machine.phase))") }

        var nod = false
        if case .offer = before, case .working = machine.phase { nod = true }
        pill.show(machine.face, nod: nod)

        // Keys exist only while an offer is on screen.
        if machine.keysActive, !hotKeys.isActive {
            let failed = hotKeys.activate()
            keyFailures = failed.map { "\($0.key.label) (\($0.key.meaning.lowercased())) could not be registered: error \($0.value)" }.sorted()
            Log.write(failed.isEmpty ? "keys on: \(PillKey.allCases.map(\.label).joined(separator: " "))"
                                     : "keys FAILED: \(keyFailures.joined(separator: "; "))")
        } else if !machine.keysActive, hotKeys.isActive {
            hotKeys.deactivate()
            Log.write("keys off")
        }

        // VoiceOver hears a new offer and every result once.
        if machine.phase != before, let face = machine.face {
            var words = face.text
            if case .offer = machine.phase {
                words = (face.demo ? "Pip, demo offer: " : "Pip: ") + face.text + " \(PillKey.yes.spoken) for yes, \(PillKey.waveOff.spoken) to send Pip away."
            }
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: words,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        }
        if case .failed = machine.phase { refreshAccess() }
    }

    private static func name(_ phase: PillMachine.Phase) -> String {
        switch phase {
        case .watching: return "watching"
        case .offer(let o): return "offer \(o.offerID) case=\(o.caseID) due=\(o.due)\(o.isDemo ? " demo" : "")"
        case .working(let o, let step): return "working \(o.offerID) step=\(step)"
        case .undoing(let o): return "undoing \(o.offerID)"
        case .done(let text, _): return "done <\(text)>"
        case .failed(let text): return "failed <\(text)>"
        case .warn: return "warn"
        }
    }

    /// `--demo-offer`: one sample offer through the same machine. Marked "Demo" in the pill and in
    /// History. A reminder is saved only if the person says yes.
    func showDemoOffer() {
        guard demoMode else { return }
        demoSerial += 1
        driver.send(.demo(.demo(serial: Int(Date().timeIntervalSince1970) * 10 + demoSerial)))
    }

    // MARK: Receipts and permissions

    func refreshReceipts() {
        receipts = book.history
        refreshAccess()
    }

    func refreshAccess() {
        reminders = store.access()
    }

    /// The newest thing Undo can still take back (for the menu-bar menu).
    var lastUndoable: Receipt? { receipts.first(where: \.canUndo) }

    /// Undo from History or the menu-bar menu: the same rules as the pill's Undo.
    func undo(_ receipt: Receipt) {
        Task {
            let result = await actions.undo(proposalID: receipt.proposalID)
            Log.write("undo \(receipt.proposalID) -> \(result)")
            switch result {
            case .removed: historyNote = nil
            case .alreadyGone: historyNote = ActionMessage.gone("Reminders")
            case .refused: historyNote = ActionMessage.edited
            case .failed(let message): historyNote = message
            }
            refreshReceipts()
        }
    }

    /// The person clicked "Allow": macOS shows its own Reminders prompt.
    func askForReminders() {
        Task {
            reminders = await store.requestAccess()
        }
    }

    func openRemindersSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")
    }

    /// The person clicked the button: macOS adds Pip to the Accessibility list and shows its own
    /// note; then the right pane opens. Pip never switches the permission on by itself.
    func openAccessibilitySettings() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func showDataFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.root])
    }

    private func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
}
