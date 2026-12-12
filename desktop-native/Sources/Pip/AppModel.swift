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
            watching ? tables?.start() : tables?.stop()
            watching ? pill.greet() : pill.sayGoodbye()
        }
    }
    var watchedApps: String
    /// "Listen after offers": Eti listens by itself for a few seconds when an offer appears.
    /// UI only for now (VoiceSetting.previewOnly): the voice demo reads it, no microphone is opened.
    var listenAfterOffers: Bool {
        didSet {
            guard listenAfterOffers != oldValue else { return }
            UserDefaults.standard.set(listenAfterOffers, forKey: VoiceSetting.listenAfterOffersKey)
            tableRoutine.input?.listenAfterOffers = listenAfterOffers
        }
    }

    let demoMode: Bool
    /// `--demo-numbers` / `--demo-routine=…`: one routine with made-up items (RoutineDemo.swift). nil without a flag.
    let routineDemo: RoutineDemo?
    let paths = AppPaths()
    let today: String?   // PIP_TODAY passed through to the server, if set

    @ObservationIgnored private var supervisor: BackendSupervisor!
    @ObservationIgnored private var driver: PillDriver!
    @ObservationIgnored private var actions: ActionService!
    @ObservationIgnored private var book: ReceiptBook!
    @ObservationIgnored private let store = EventKitReminderStore()
    @ObservationIgnored private let pill = PillController()
    @ObservationIgnored private let hotKeys = HotKeys()
    /// The real table routine (PipCore's engine) and the glue that finds its tables in Numbers.
    @ObservationIgnored private let tableRoutine = TableRoutine()
    @ObservationIgnored private var tables: TableWatcher?
    @ObservationIgnored private var follower: FeedFollower?
    @ObservationIgnored private var feedClient: FeedClient?
    @ObservationIgnored private var followedPort: Int?
    @ObservationIgnored private var demoSerial = 0
    @ObservationIgnored private var started = false

    private init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["watching": true, "watchedApps": BackendPlan.defaultApps,
                                     VoiceSetting.listenAfterOffersKey: true])
        watching = defaults.bool(forKey: "watching")
        listenAfterOffers = defaults.bool(forKey: VoiceSetting.listenAfterOffersKey)
        watchedApps = defaults.string(forKey: "watchedApps") ?? BackendPlan.defaultApps
        demoMode = CommandLine.arguments.contains("--demo-offer")
        routineDemo = RoutineDemo.Script(arguments: CommandLine.arguments).map(RoutineDemo.init)
        today = BackendPlan.cleanToday(ProcessInfo.processInfo.environment["PIP_TODAY"])
    }

    // MARK: Start and stop

    func start() {
        guard !started else { return }
        started = true
        umask(0o077)                              // everything the app and its children create is private
        try? paths.prepare()
        Log.open(paths)
        Log.write("start demo=\(demoMode) routine-demo=\(routineDemo?.kind.rawValue ?? "-") today=\(today ?? "-")")

        book = ReceiptBook(url: paths.receipts)
        receiptsProblem = book.loadProblem
        actions = ActionService(target: ReminderTarget(store: store), book: book)
        driver = PillDriver(actions: actions) { [weak self] action, offer in
            guard let client = await self?.feedClient else { return .unknown("no feed") }
            return await client.act(action, offerID: offer.offerID, revision: offer.revision)
        }
        driver.onChange = { [weak self] before in self?.pillChanged(from: before) }
        driver.onReceipt = { [weak self] in self?.refreshReceipts() }
        // While the routine demo or a table routine is on screen, the pill's buttons and keys belong to it.
        pill.scene.onAccept = { [weak self] in
            guard let self else { return }
            switch self.owner {
            case .demo(let demo): demo.accept()
            case .table: self.tableRoutine.accept()
            case .machine: self.driver.send(.accept)
            }
        }
        pill.scene.onWaveOff = { [weak self] in
            guard let self else { return }
            switch self.owner {
            case .demo(let demo): demo.waveOff()
            case .table: self.tableRoutine.waveOff()
            case .machine: self.driver.send(.waveOff)
            }
        }
        pill.scene.onUndo = { [weak self] in
            guard let self else { return }
            switch self.owner {
            case .demo(let demo): demo.undo()
            case .table: self.tableRoutine.undo()
            case .machine: self.driver.send(.undo)
            }
        }
        pill.onHover = { [weak self] inside in
            guard let self else { return }
            switch self.owner {
            case .demo(let demo): demo.hover(inside)
            case .table: self.tableRoutine.hover(inside)
            case .machine: self.driver.send(.hover(inside))
            }
        }
        // PREVIEW: only the voice demo answers the talk chip and the talk key. The real pill has
        // no mic chip until PipCore carries the voice fields; then this goes to the driver.
        pill.scene.onTalk = { [weak self] event in
            guard let self else { return }
            switch self.owner {
            case .demo(let demo): demo.talk(event)
            case .table: self.tableRoutine.talk(event)
            case .machine: break
            }
        }
        hotKeys.onKey = { [weak self] key, pressed in
            guard let self else { return }
            if key == .speak {
                // The one key that is held: down starts listening, up ends it.
                Log.write("key speak \(pressed ? "down" : "up")")
                switch self.owner {
                case .demo(let demo): demo.talk(pressed ? .press : .release)
                case .table: self.tableRoutine.talk(pressed ? .press : .release)
                case .machine: break
                }
                return
            }
            guard pressed else { return }
            Log.write("key \(key)")
            switch self.owner {
            case .demo(let demo):
                switch key {
                case .yes: demo.accept()
                case .waveOff: if demo.isTalking { demo.talk(.cancel) } else { demo.waveOff() }   // while holding: forget the words
                case .why: demo.toggleWhy()
                case .speak: break
                }
                return
            case .table:
                switch key {
                case .yes: self.tableRoutine.accept()
                case .waveOff:
                    if self.tableRoutine.isTalking { self.tableRoutine.talk(.cancel) } else { self.tableRoutine.waveOff() }
                case .why: self.tableRoutine.toggleWhy()
                case .speak: break
                }
                return
            case .machine:
                break
            }
            switch key {
            case .yes: self.driver.send(.accept)
            case .waveOff: self.driver.send(.waveOff)
            case .why: self.driver.send(.toggleWhy)
            case .speak: break
            }
        }
        routineDemo?.onChange = { [weak self] look, nod in self?.routineChanged(look, nod: nod) }
        routineDemo?.listensAfterOffers = { [weak self] in self?.listenAfterOffers ?? true }
        tableRoutine.onChange = { [weak self] look, nod in self?.tableChanged(look, nod: nod) }
        tableRoutine.mayShow = { [weak self] in self?.routineOnScreen == nil }
        // PipCore's voice input. MacVoice asks for nothing: without granted microphone and speech
        // access it is unavailable and the table pill has no mic chip.
        let input = OfferInput(voice: MacVoice())
        input.listenAfterOffers = listenAfterOffers
        tableRoutine.input = input
        tables = TableWatcher(source: MemoryTableDemo.make(arguments: CommandLine.arguments) ?? NumbersSource.make(),
                              routine: tableRoutine)
        if watching { tables?.start() }

        supervisor = BackendSupervisor(paths: paths)
        supervisor.onChange = { [weak self] in self?.backendChanged() }
        refreshReceipts()
        refreshAccess()
        watching ? startBackend() : pauseBackend()

        if demoMode {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.showDemoOffer() }
        }
        if routineDemo != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.playRoutineDemo() }
        }
    }

    /// Quit: hide the pill, drop the keys, end both children.
    func shutdown() {
        guard started else { return }
        Log.write("quit")
        hotKeys.deactivate()
        tables?.stop()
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
                follower.start { [weak self] snapshot in await self?.feedArrived(snapshot, port: port) }
                self.follower = follower
            }
        }
        if backend.isRunning { Task { await loadRoutines() } }
    }

    private func feedArrived(_ snapshot: FeedSnapshot?, port: Int) {
        guard followedPort == port else { return }   // from a feed that is no longer followed
        feed = snapshot
        driver.send(.feed(snapshot))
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

    /// The routine demo, while it has something on screen.
    private var routineOnScreen: RoutineDemo? {
        routineDemo?.isOnScreen == true ? routineDemo : nil
    }

    /// Who the pill's buttons and keys belong to right now.
    private enum PillOwner {
        case demo(RoutineDemo)
        case table
        case machine
    }

    private var owner: PillOwner {
        if let demo = routineOnScreen { return .demo(demo) }
        if tableRoutine.isOnScreen { return .table }
        return .machine
    }

    private func pillChanged(from before: PillMachine.Phase) {
        let machine = driver.machine
        let look = machine.face.map(PillLook.init)
        guard machine.phase != before || pill.scene.face != look else { return }
        if machine.phase != before { Log.write("pill \(Self.name(machine.phase))") }
        // The routine demo or a table routine keeps the pill until it is over; then the machine's state is drawn again.
        guard routineOnScreen == nil, !tableRoutine.isOnScreen else { return }

        var nod = false
        if case .offer = before, case .working = machine.phase { nod = true }
        pill.show(look, nod: nod)
        setKeys(machine.keysActive ? PillKey.basic : [])

        // VoiceOver hears a new offer and every result once.
        if machine.phase != before, let look {
            if case .offer = machine.phase { announceOffer(look) } else { announce(look.text) }
        }
        if case .failed = machine.phase { refreshAccess() }
    }

    /// Keys exist only while the pill needs them: an offer is on screen, or rows can be stopped.
    /// The talk key comes on top only while the pill shows the mic chip.
    private func setKeys(_ wanted: [PillKey]) {
        if wanted.isEmpty {
            guard hotKeys.isActive else { return }
            hotKeys.deactivate()
            keysHeld = []
            Log.write("keys off")
        } else if wanted != keysHeld {
            keysHeld = wanted
            let failed = hotKeys.activate(wanted)
            keyFailures = failed.map { "\($0.key.label) (\($0.key.meaning.lowercased())) could not be registered: error \($0.value)" }.sorted()
            Log.write(failed.isEmpty ? "keys on: \(wanted.map(\.label).joined(separator: " "))"
                                     : "keys FAILED: \(keyFailures.joined(separator: "; "))")
        }
    }

    @ObservationIgnored private var keysHeld: [PillKey] = []

    private func announceOffer(_ look: PillLook) {
        var words = (look.demo ? "Eti, demo offer: " : "Eti: ") + look.text
        if let routine = look.routine {
            words += " \(routine.remainingCount == 1 ? "1 item" : "\(routine.remainingCount) items"), into \(routine.destination)."
        }
        if look.voice?.listening == true { words += " The microphone is on for a few seconds: say yes or no." }
        announce(words + " \(PillKey.yes.spoken) for yes, \(PillKey.waveOff.spoken) to send Eti away.")
    }

    private func announce(_ words: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: words,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    // MARK: Routine demo

    /// The demo flags: plays one routine with made-up items. Nothing is written anywhere.
    /// `outcome` nil: the one from the launch flag.
    func playRoutineDemo(_ outcome: RoutineDemo.Outcome? = nil) {
        guard let routineDemo, !routineDemo.isOnScreen, !driver.machine.isVisible, !tableRoutine.isOnScreen else { return }
        routineDemo.play(outcome)
    }

    @ObservationIgnored private var routineStage = RoutineDemo.Stage.off
    @ObservationIgnored private var voiceSaid: String?

    private func routineChanged(_ look: PillLook?, nod: Bool) {
        guard let routineDemo else { return }
        let before = routineStage
        routineStage = routineDemo.stage
        if routineStage != before { Log.write("routine demo \(routineStage)") }
        guard let look else {
            // Over: back to whatever the real machine shows (usually nothing).
            voiceSaid = nil
            pill.show(driver.machine.face.map(PillLook.init), nod: false)
            setKeys(driver.machine.keysActive ? PillKey.basic : [])
            return
        }
        pill.show(look, nod: nod)
        setKeys(routineDemo.keys)
        // VoiceOver hears once what Eti understood, and once when the mic goes on or off.
        let said = Self.voiceWords(look)
        if said != voiceSaid {
            voiceSaid = said
            if let said {
                Log.write("voice \(Self.voiceState(look))")   // the state only, never the words
                if routineStage == before { announce(said) }
            }
        }
        guard routineStage != before else { return }
        switch routineStage {
        case .offer: announceOffer(look)
        case .working(let item): if item == 1 { announce("\(look.text). \(PillKey.waveOff.spoken) stops.") }
        default: announce(look.text)
        }
    }

    // MARK: Table routine

    @ObservationIgnored private var tableStage = TableRoutine.Stage.off
    @ObservationIgnored private var tableSaid: String?

    /// The real table routine changed. Logged by state and counts only, never cell values.
    private func tableChanged(_ look: PillLook?, nod: Bool) {
        let before = tableStage
        tableStage = tableRoutine.stage
        // The engine's pill text has counts only, no cell values; the item marks are states.
        let said = look.map { "\($0.text) | \($0.routine?.items.map { "\($0.state)" }.joined(separator: ",") ?? "-")" }
        if tableStage != before || said != tableSaid {
            tableSaid = said
            Log.write("table \(tableStage) <\(said ?? "")>")
        }
        guard let look else {
            // Over: back to whatever the real machine shows (usually nothing).
            pill.show(driver.machine.face.map(PillLook.init), nod: false)
            setKeys(driver.machine.keysActive ? PillKey.basic : [])
            return
        }
        pill.show(look, nod: nod)
        setKeys(tableRoutine.keys)
        playTableDemo(look)
        guard tableStage != before else { return }
        switch tableStage {
        case .review: announceOffer(look)
        case .working: announce("\(look.text). \(PillKey.waveOff.spoken) stops.")
        default: announce(look.text)
        }
    }

    /// `--demo-table=yes,stop,undo`: the made-up person's key presses, through the same calls as the keys.
    @ObservationIgnored private let tableDemoWords = MemoryTableDemo.words(CommandLine.arguments) ?? []
    @ObservationIgnored private var tableDemoStopped = false

    private func playTableDemo(_ look: PillLook) {
        let routine = tableRoutine
        switch routine.stage {
        case .review where tableDemoWords.contains("yes"):
            let id = routine.reviewID
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if routine.reviewID == id { routine.accept() }
            }
        case .working where tableDemoWords.contains("stop") && !tableDemoStopped:
            if (look.routine?.verifiedCount ?? 0) >= 1 {
                tableDemoStopped = true
                routine.waveOff()
            }
        case .result where tableDemoWords.contains("undo"):
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if routine.stage == .result { routine.undo() }
            }
        default:
            break
        }
    }

    /// What VoiceOver says about the mic for this look. nil: nothing new to say.
    private static func voiceWords(_ look: PillLook) -> String? {
        guard let voice = look.voice, voice.micAvailable else { return nil }
        if voice.intent != nil, case .eti(let line) = look.line {
            return voice.intent == .unclear ? "\(line). The keys still work." : "Understood: \(line)"
        }
        return voice.listening ? "Microphone on" : "Microphone off"
    }

    private static func voiceState(_ look: PillLook) -> String {
        guard let voice = look.voice else { return "-" }
        if let intent = voice.intent { return "understood \(intent)" }
        if voice.listening { return voice.listenEndsAt == nil ? "mic on (held)" : "mic on" }
        return "mic off"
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

    /// The person clicked the button: macOS adds the app to the Accessibility list and shows its own
    /// note; then the right pane opens. The app never switches the permission on by itself.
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
