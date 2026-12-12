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

/// What the window shows: the run's story, Settings, or the first-start screen.
enum Tab: Equatable {
    case story, knows, activity, routines, connectors, settings, welcome, demo
}

/// Everything the window, the menu-bar item and the pill share. Lives on the main actor.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    // What the views read
    var tab: Tab = .story
    /// The current or latest run, as the window tells it. nil: no run yet.
    var story: RunStory?
    /// When that run began, and its name in the saved list.
    var storyID = ""
    var storyDate = Date()
    /// The last approved table run, with its Undo, also while a newer offer is asked.
    var keptStory: RunStory?
    var keptID = ""
    /// Table fills on this Mac, newest first.
    var tableRuns: [TableRecord] = []
    /// The table pairs the person taught by example, newest first.
    var learnedRoutines: [LearnedRoutine] = []
    /// Work learned from rows the person typed from a document.
    var habits: [Habit] = []
    var learnsHabits = true
    /// The person's own sentences, newest first. Eti follows the ones that name something; the rest are notes.
    var ownRules: [OwnRule] = []
    /// The person's limit for table offers.
    var rule: RuleBook.Rule?
    /// `--demo-setup`: the first start plays its walk with made-up work, and says so.
    let setupDemo = CommandLine.arguments.contains("--demo-setup")
    /// The first-start screen was read and "Start watching" pressed. Until then Eti watches nothing.
    var welcomed: Bool
    /// What macOS allows right now (first-start screen and Settings).
    var access = Access()
    /// Paused routines make no offers.
    var tableFillPaused: Bool {
        didSet {
            guard tableFillPaused != oldValue else { return }
            UserDefaults.standard.set(tableFillPaused, forKey: RoutineKind.tableFill.pausedKey)
            syncTables()
        }
    }
    var remindersPaused: Bool {
        didSet {
            guard remindersPaused != oldValue else { return }
            UserDefaults.standard.set(remindersPaused, forKey: RoutineKind.reminders.pausedKey)
            if started { driver.send(.feed(remindersPaused ? nil : feed)) }   // an offer on the pill leaves with it
        }
    }
    /// macOS is showing its microphone or speech question right now.
    var askingForVoice = false
    var voiceModel = VoiceModelState.basic
    private(set) var voicePreparationNote: String?
    @ObservationIgnored private var voicePreparation: Task<Void, Never>?
    @ObservationIgnored private var preparedVoice = false
    /// macOS's own login item for Etc. Off unless the person turns it on.
    var opensAtLogin = false
    var loginNote: String?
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
            syncTables()
            if !watching { stopTelling() }
            listenForTalkKey()
            watching ? pill.greet() : pill.sayGoodbye()
        }
    }
    var watchedApps: String
    /// "Listen after offers": Eti listens by itself while an offer is on screen
    /// (table reviews and reminder offers; the voice demo reads it too).
    var listenAfterOffers: Bool {
        didSet {
            guard listenAfterOffers != oldValue else { return }
            UserDefaults.standard.set(listenAfterOffers, forKey: VoiceSetting.listenAfterOffersKey)
            tableRoutine.input?.listenAfterOffers = listenAfterOffers
            mailVoice.input.listenAfterOffers = listenAfterOffers
        }
    }

    /// Held in any app to tell Eti what to do (TalkKey.swift).
    var talkKey: TalkKeyChoice = .saved {
        didSet {
            guard talkKey != oldValue else { return }
            UserDefaults.standard.set(talkKey.rawValue, forKey: TalkKeyChoice.defaultsKey)
            listenForTalkKey()
        }
    }

    /// Ask OpenAI when the rules are not enough. The key is in the Keychain.
    var usesOpenAI: Bool { didSet { if usesOpenAI != oldValue { modelsChanged() } } }
    private(set) var hasOpenAIKey = KeyStore.exists
    private(set) var modelLine = ""
    private static let usesOpenAIKey = "usesOpenAI"

    let demoMode: Bool
    /// `--demo-numbers` / `--demo-routine=…`: one routine with made-up items (RoutineDemo.swift). nil without a flag.
    let routineDemo: RoutineDemo?
    let paths = AppPaths()
    let today: String?   // PIP_TODAY passed through to the server, if set
    /// The table review or the routine demo is on screen and may use the microphone.
    var teachMicBusy: Bool { tell.isOnScreen || tableRoutine.isOnScreen || routineOnScreen != nil }

    /// Teach Eti: record a routine once, then confidence offers, review and self-heal (TeachEtiState.swift).
    let teach = TeachEtiModel()

    /// The hidden stage mode (LiveDemo.swift).
    let liveDemo = LiveDemo()

    @ObservationIgnored private var supervisor: BackendSupervisor!
    @ObservationIgnored private var driver: PillDriver!
    @ObservationIgnored private var actions: ActionService!
    @ObservationIgnored private var book: ReceiptBook!
    @ObservationIgnored private var runBook = TableRunBook(url: nil)
    @ObservationIgnored private var ruleBook = RuleBook(url: nil)
    @ObservationIgnored private var savedBook = SavedRoutineBook(url: nil)
    private(set) var savedNumbers: [SavedRoutine] = []
    private(set) var localRuleSets: [SavedRoutine] = []
    private(set) var globalRules: [String] = []
    private(set) var routineError: String?
    @ObservationIgnored private var routineBook = RoutineBook(url: nil)
    @ObservationIgnored private var habitBook = HabitBook(url: nil)
    @ObservationIgnored private var ownRuleBook = OwnRuleBook(url: nil)
    /// The run that last taught a routine. Each run teaches once, so a forgotten routine stays forgotten.
    @ObservationIgnored private var taughtBy: String?
    @ObservationIgnored private let store = EventKitReminderStore()
    @ObservationIgnored private let pill = PillController()
    @ObservationIgnored private let hotKeys = HotKeys()
    /// The real table routine (PipCore's engine) and the glue that finds its tables in Numbers.
    @ObservationIgnored private let tableRoutine = TableRoutine()
    @ObservationIgnored private var tables: TableWatcher?
    /// The app, window and PDF in front, for recognising known work. In memory for 90 seconds.
    @ObservationIgnored private let trail = ActivityTrail()
    /// Voice for the reminder offer (OfferVoice.swift).
    @ObservationIgnored private let mailVoice = MailVoice(input: OfferInput(voice: MacVoice()))
    /// Telling Eti what to do while nothing is offered (TellEti.swift).
    @ObservationIgnored private let tell = TellEti(input: OfferInput(voice: MacVoice()))
    @ObservationIgnored private let heldKey = TalkKey()
    /// Who got the press of the talk key. The release goes to the same one.
    @ObservationIgnored private var talkingTo: PillOwner?
    @ObservationIgnored private var follower: FeedFollower?
    @ObservationIgnored private var feedClient: FeedClient?
    @ObservationIgnored private var followedPort: Int?
    @ObservationIgnored private var demoSerial = 0
    @ObservationIgnored private var started = false

    private init() {
        let defaults = UserDefaults.standard
        // A normal app, including one with macOS grants, requires an explicit choice.
        // Registration never overrides a saved opt-out.
        let hackathonVoiceDefault = Bundle.main.object(forInfoDictionaryKey: "EtcHackathonVoice") as? Bool == true
        defaults.register(defaults: ["watching": true, "watchedApps": BackendPlan.defaultApps,
                                     VoiceSetting.listenAfterOffersKey: hackathonVoiceDefault,
                                     "etiVoiceConsent": hackathonVoiceDefault])
        // A demo flag skips the first-start screen (and does not mark it as read): the demo must play.
        let demoFlag = CommandLine.arguments.contains { $0.hasPrefix("--demo-") }
        let welcomed = defaults.bool(forKey: Self.welcomedKey) || demoFlag
        self.welcomed = welcomed
        watching = defaults.bool(forKey: "watching") && welcomed
        tableFillPaused = defaults.bool(forKey: RoutineKind.tableFill.pausedKey)
        remindersPaused = defaults.bool(forKey: RoutineKind.reminders.pausedKey)
        usesOpenAI = defaults.bool(forKey: Self.usesOpenAIKey)
        listenAfterOffers = MacVoice.microphoneEnabled && defaults.bool(forKey: VoiceSetting.listenAfterOffersKey)
        watchedApps = defaults.string(forKey: "watchedApps") ?? BackendPlan.defaultApps
        demoMode = CommandLine.arguments.contains("--demo-offer")
        routineDemo = RoutineDemo.Script(arguments: CommandLine.arguments).map(RoutineDemo.init)
        today = BackendPlan.cleanToday(ProcessInfo.processInfo.environment["PIP_TODAY"])
        // `--window=settings` (or welcome) opens the window on that screen, for demos and checks.
        switch CommandLine.arguments.first(where: { $0.hasPrefix("--window=") })?.dropFirst("--window=".count) {
        case "settings": tab = .settings
        case "knows": tab = .knows
        case "activity": tab = .activity
        case "routines": tab = .routines
        case "connectors": tab = .connectors
        case "welcome": tab = .welcome
        default: tab = welcomed && !setupDemo ? .story : .welcome
        }
    }

    // MARK: Start and stop

    func start() {
        guard !started else { return }
        started = true
        umask(0o077)                              // everything the app and its children create is private
        try? paths.prepare()
        Log.open(paths)
        MacVoice.onDiagnostic = { reason, code in
            Log.write("voice \(reason.rawValue) code=\(code ?? 0)")
        }
        Log.write("start demo=\(demoMode) routine-demo=\(routineDemo?.kind.rawValue ?? "-") today=\(today ?? "-")")

        book = ReceiptBook(url: paths.receipts)
        receiptsProblem = book.loadProblem
        if tableDemo {                            // made-up tables: nothing is saved, no app to bring forward
            tableRoutine.bringFront = { true }
        } else {
            runBook = TableRunBook(url: paths.tableRuns)
            ruleBook = RuleBook(url: paths.rules)
            routineBook = RoutineBook(url: paths.learnedRoutines)
            savedBook = SavedRoutineBook(url: paths.learnedRoutines.deletingLastPathComponent()
                .appendingPathComponent("saved-numbers.json"))
            habitBook = HabitBook(url: paths.habits)
            ownRuleBook = OwnRuleBook(url: paths.ownRules)
        }
        tableRoutine.savedRoutines = savedBook
        tableRoutine.onRoutinesChanged = { [weak self] in self?.reloadSavedNumbers() }
        reloadSavedNumbers()
        documentFiles = tableDemo ? nil : DocumentSource.current(CommandLine.arguments)
        if documentFiles != nil {
            tableRoutine.bringFront = { true }    // saved files: no app to bring forward
        }
        tableRuns = runBook.all
        rule = ruleBook.rule
        refreshLearnedRoutines()
        showHabits()
        ownRules = ownRuleBook.all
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
            if self.teach.ownsPill { self.teach.accept(); return }
            switch self.owner {
            case .demo(let demo): demo.accept()
            case .table: self.tableRoutine.accept()
            case .tell: break
            case .machine: self.driver.send(.accept)
            }
        }
        pill.scene.onWaveOff = { [weak self] in
            guard let self else { return }
            if self.teach.ownsPill { self.teach.cancelVoice(); self.teach.waveOff(); return }
            switch self.owner {
            case .demo(let demo): demo.waveOff()
            case .table: self.tableRoutine.escape()   // Not now on the save question, else away
            case .tell: self.stopTelling()
            case .machine: self.driver.send(.waveOff)
            }
        }
        pill.scene.onSaveRoutine = { [weak self] in
            guard let self, case .table = self.owner, !self.teach.ownsPill else { return }
            self.tableRoutine.saveRoutine(named: nil)
        }
        pill.scene.onUndo = { [weak self] in
            guard let self else { return }
            if self.teach.ownsPill { self.teach.undo(); return }
            switch self.owner {
            case .demo(let demo): demo.undo()
            case .table: self.tableRoutine.undo()
            case .tell: break
            case .machine: self.driver.send(.undo)
            }
        }
        pill.scene.onReward = { [weak self] in self?.reward() }
        tableRoutine.onPraise = { [weak self] in self?.reward() }
        tableRoutine.saveAsked = { [weak self] in self?.pill.scene.asksSave ?? false }
        pill.scene.onDropRow = { [weak self] item in
            guard let self, !self.teach.ownsPill, case .table = self.owner else { return }
            self.tableRoutine.leaveOut(item)
        }
        pill.onHover = { [weak self] inside in
            guard let self else { return }
            if self.teach.ownsPill { self.teach.hover(inside); return }
            switch self.owner {
            case .demo(let demo): demo.hover(inside)
            case .table: self.tableRoutine.hover(inside)
            case .tell: break
            case .machine: self.driver.send(.hover(inside))
            }
        }
        pill.scene.onTalk = { [weak self] event in
            guard let self else { return }
            switch self.owner {
            case .demo(let demo): demo.talk(event)
            case .table: self.tableRoutine.talk(event)
            case .tell: self.tell.talk(event)
            case .machine: self.mailVoice.talk(event)
            }
        }
        hotKeys.onKey = { [weak self] key, pressed in
            guard let self else { return }
            if self.teach.ownsPill {
                if pressed { self.teach.handle(key) }
                return
            }
            if key == .speak {
                // The one key that is held: down starts listening, up ends it.
                Log.write("key speak \(pressed ? "down" : "up")")
                switch self.owner {
                case .demo(let demo): demo.talk(pressed ? .press : .release)
                case .table: self.tableRoutine.talk(pressed ? .press : .release)
                case .tell: break
                case .machine: self.mailVoice.talk(pressed ? .press : .release)
                }
                return
            }
            guard pressed else { return }
            Log.write("key \(key)")
            switch self.owner {
            case .demo(let demo):
                switch key {
                case .yes: if demo.stage == .done { self.reward() } else { demo.accept() }
                case .waveOff: if demo.isTalking { demo.talk(.cancel) } else { demo.waveOff() }   // while holding: forget the words
                case .why: demo.toggleWhy()
                case .speak: break
                }
                return
            case .table:
                switch key {
                case .yes:
                    // A finished run: the yes key is a treat, until the pill asks "Save as …?". From
                    // then on it is the Save button. Never a save before the question is on screen.
                    if TableRoutine.yesKeyIsTreat(takesTreat: self.tableRoutine.takesTreat,
                                                  saveWaits: self.tableRoutine.candidate != nil,
                                                  asked: self.pill.scene.asksSave) { self.reward() }
                    else { self.tableRoutine.accept() }
                case .waveOff:
                    if self.tableRoutine.isTalking { self.tableRoutine.talk(.cancel) }
                    else { self.tableRoutine.escape() }   // Not now on the save question, else away
                case .why: self.tableRoutine.toggleWhy()
                case .speak: break
                }
                return
            case .tell:
                if key == .waveOff { self.stopTelling() }
                return
            case .machine:
                break
            }
            switch key {
            case .yes: if self.machineTakesTreat { self.reward() } else { self.driver.send(.accept) }
            case .waveOff: if self.mailVoice.isTalking { self.mailVoice.talk(.cancel) } else { self.driver.send(.waveOff) }
            case .why: self.driver.send(.toggleWhy)
            case .speak: break
            }
        }
        routineDemo?.onChange = { [weak self] look, nod in self?.routineChanged(look, nod: nod) }
        // Teach Eti draws on the same pill; its Done chip ends the recording.
        if !demoMode && !tableDemo && !setupDemo {
            teach.bridge = TeachBridge(teach, root: paths.root, repo: { [weak self] in self?.repoRoot }) { [weak self] in
                guard let self, self.watching else { return [] }
                return self.watchedApps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }
            teach.bridge?.assist = { [weak self] in self?.modelAPI?.helperAccess ?? [:] }
        }
        teach.mayStart = { [weak self] in
            guard let self else { return false }
            self.tableRoutine.endNudge()
            return self.routineOnScreen == nil && !self.tableRoutine.isOnScreen && !self.tell.isOnScreen
                && !self.driver.machine.isVisible
        }
        teach.onPill = { [weak self] look, nod in
            guard let self else { return }
            if let look {
                self.pill.show(look, nod: nod)
                self.setKeys(self.teach.keys, plainEscape: true)
            } else {
                self.setKeys([])
                self.pillChanged(from: self.driver.machine.phase)
            }
        }
        pill.scene.onTeachDone = { [weak self] in self?.teach.finishRecording() }
        // Click-to-talk improvements on the Teach Eti pill. Never while another routine holds the mic.
        pill.scene.onTeachMic = { [weak self] in self?.teach.toggleVoice() }
        teach.micBusy = { [weak self] in self?.teachMicBusy ?? false }
        routineDemo?.listensAfterOffers = { [weak self] in self?.listenAfterOffers ?? true }
        tableRoutine.onChange = { [weak self] look, nod in self?.tableChanged(look, nod: nod) }
        tableRoutine.mayShow = { [weak self] in self?.routineOnScreen == nil && self?.teach.ownsPill == false }
        tableRoutine.mayNudge = { [weak self] in self?.driver.machine.isVisible == false && self?.tell.isOnScreen == false }
        // PipCore's voice input. The first offer with "Listen after offers" on lets macOS ask for the
        // microphone and speech recognition; without them there is no mic chip, keys only.
        mailVoice.input.listenAfterOffers = listenAfterOffers
        mailVoice.onChange = { [weak self] in self?.pillChanged(from: self?.driver.machine.phase ?? .watching) }
        mailVoice.onWhy = { [weak self] in self?.driver.send(.toggleWhy) }
        mailVoice.respond = { [weak self] note in
            guard let self, let client = self.feedClient else { return nil }
            return await self.driver.respond(to: note, via: client)
        }
        let input = OfferInput(voice: MacVoice())
        input.onDiagnostic = { [weak self] reason in
            Log.write("voice table \(reason.rawValue)")
            if reason == .accessGranted {
                self?.access.microphone = Permissions.microphone()
                self?.prepareVoiceIfNeeded()
            }
        }
        mailVoice.input.onDiagnostic = { reason in Log.write("voice mail \(reason.rawValue)") }
        input.listenAfterOffers = listenAfterOffers
        tableRoutine.input = input
        let rules = ruleBook, routines = routineBook, own = ownRuleBook
        tableRoutine.interpret = { [weak self] said, preview in
            guard let api = await self?.modelAPI else { return nil }
            return await api.tableChange(said, in: preview, today: DayDate(date: Date()))
        }
        tables = TableWatcher(source: MemoryTableDemo.make(arguments: CommandLine.arguments)
                                  ?? documentFiles.map(DocumentSource.make) ?? NumbersSource.make(),
                              trail: trail, routine: tableRoutine, limit: { rules.limit }, names: { own.names }, isOff: { $0.fromRoutine == nil && routines.isOff($0) }, habits: habitBook)
        connectTables()
        tell.onChange = { [weak self] look in self?.tellChanged(look) }
        tell.onTold = { [weak self] words in self?.tellEti(words) }
        tell.askForMicrophone = { [weak self] in
            guard let self, MacVoice.microphoneEnabled, Permissions.canAskForVoice else { return false }
            self.askForMicrophone()
            return true
        }
        heldKey.onTalk = { [weak self] event in self?.talk(event) }
        listenForTalkKey()
        trail.allows = { [weak self] id in
            if NumbersApp.ids.contains(id) || id == "com.apple.Preview" { return true }
            let name = NSWorkspace.shared.frontmostApplication?.localizedName?.lowercased()
            return self?.watchedApps.split(separator: ",").contains {
                $0.trimmingCharacters(in: .whitespaces).lowercased() == name
            } ?? false
        }
        syncTables()
        opensAtLogin = LoginItem.isOn

        supervisor = BackendSupervisor(paths: paths, python: RepoLocator.python(in: Bundle.main.bundleURL))
        supervisor.models = modelAccess()
        supervisor.onChange = { [weak self] in self?.backendChanged() }
        refreshReceipts()
        refreshAccess()
        liveDemo.model = self
        if !scripted { liveDemo.begin() }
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
        teach.bridge?.cancel()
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

    /// True for a normal build: the engine runs from inside the app, so there is no folder to choose.
    var hasOwnEngine: Bool {
        repoRoot.map { $0 == RepoLocator.bundled(in: Bundle.main.bundleURL) } ?? false
    }

    func startBackend() {
        let repo = repoRoot
        let apps = watchedApps
        Task { await supervisor.start(repo: repo, apps: apps, today: today) }
    }

    // MARK: OpenAI, only when the rules are not enough

    /// Demos and the film stay on rules, whatever the switch says.
    private var scripted: Bool { CommandLine.arguments.contains { $0.hasPrefix("--demo-") } }

    private func modelAccess() -> ModelAccess {
        usesOpenAI && !scripted ? ModelAccess(key: KeyStore.read()) : .rulesOnly
    }

    /// The local API, while it may ask a model.
    private var modelAPI: LocalAPI? {
        supervisor.models.isOn ? supervisor.localAPI : nil
    }

    /// false: this does not look like an OpenAI key, or the Keychain refused it.
    func saveOpenAIKey(_ key: String) -> Bool {
        guard KeyStore.save(key) else { return false }
        hasOpenAIKey = true
        if usesOpenAI { modelsChanged() } else { usesOpenAI = true }
        return true
    }

    func forgetOpenAIKey() {
        KeyStore.forget()
        hasOpenAIKey = false
        usesOpenAI = false
    }

    private func modelsChanged() {
        UserDefaults.standard.set(usesOpenAI, forKey: Self.usesOpenAIKey)
        modelLine = ""
        guard started else { return }
        supervisor.models = modelAccess()
        Log.write("models: \(supervisor.models)")
        if watching { startBackend() }
    }

    /// One honest line for Settings: does OpenAI answer, and how fast.
    func refreshModelLine() async {
        guard let api = modelAPI else { modelLine = watching ? "" : "Starts when Eti is watching."; return }
        modelLine = await api.modelStatus()?.line ?? "Starting…"
    }

    private func pauseBackend() {
        if teach.live { teach.waveOff(); teach.bridge?.cancel() }
        supervisor.pause()
    }

    func setWatchedApps(_ text: String) {
        let clean = BackendPlan.cleanApps(text)
        guard !clean.isEmpty, clean != watchedApps else { return }
        if teach.live && teach.session.isRecording { teach.cancelRecording() }
        if teach.live { teach.waveOff(); teach.bridge?.cancel() }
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
            if let port, let client = supervisor.feed {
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
        driver.send(.feed(remindersPaused ? nil : snapshot))   // a paused routine offers nothing
    }

    func loadRoutines() async {
        guard let api = supervisor.localAPI else {
            routinesLoaded = false
            return
        }
        guard let cards = try? await api.routines() else {
            routinesLoaded = false
            return
        }
        routines = cards
        learned = liveDemo.isOn ? [] : (try? await api.learned()) ?? []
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
        case tell
        case machine
    }

    private var owner: PillOwner {
        if let demo = routineOnScreen { return .demo(demo) }
        if tableRoutine.isOnScreen { return .table }
        if tell.isOnScreen { return .tell }
        return .machine
    }

    private func pillChanged(from before: PillMachine.Phase) {
        guard !teach.ownsPill else { return }
        let machine = driver.machine
        if machine.isVisible { tableRoutine.endNudge() }   // a real offer comes before a quiet line
        mailVoice.show(routineOnScreen == nil && !tableRoutine.isOnScreen && !tell.isOnScreen ? Self.voiceTarget(machine) : nil)
        var look = machineLook
        if case .offer = machine.phase { look?.voice = mailVoice.face }
        guard machine.phase != before || pill.scene.face != look else { return }
        if machine.phase != before { Log.write("pill \(Self.name(machine.phase))") }
        // The routine demo or a table routine keeps the pill until it is over; then the machine's state is drawn again.
        guard routineOnScreen == nil, !tableRoutine.isOnScreen, !tell.isOnScreen else { return }

        var nod = false
        if case .offer = before, case .working = machine.phase { nod = true }
        pill.show(look, nod: nod)
        setKeys(machineKeys(speak: mailVoice.micAvailable), plainEscape: machineShowsResult)

        // VoiceOver hears a new offer and every result once.
        if machine.phase != before, let look {
            if case .offer = machine.phase { announceOffer(look) } else { announce(look.text) }
        }
        if case .failed = machine.phase { refreshAccess() }
    }

    /// The feed's review behind the machine's offer, if it is the one on the pill (no demo offer).
    private static func voiceTarget(_ machine: PillMachine) -> ReviewTarget? {
        guard case .offer(let shown) = machine.phase, !shown.isDemo, let feed = machine.latest,
              let target = ReviewTarget(snapshot: feed),
              case .mail(_, shown.offerID, shown.revision, _, _, _) = target else { return nil }
        return target
    }

    /// A finished reminder is on the pill: the yes key is a treat for Eti. No offer is open then.
    private var machineTakesTreat: Bool {
        if case .done = driver.machine.phase { return driver.machine.face?.mood == .done }
        return false
    }

    /// A reminder's result is on the pill (done, failed or a warning): the × and the wave-off key close it.
    private var machineShowsResult: Bool {
        switch driver.machine.phase {
        case .done, .failed, .warn: return true
        case .watching, .offer, .working, .undoing: return false
        }
    }

    /// The machine's pill. A result gets the quiet × that sends it away.
    private var machineLook: PillLook? {
        var look = driver.machine.face.map(PillLook.init)
        look?.dismissable = machineShowsResult
        return look
    }

    /// The machine's keys: the offer's keys; for a result the wave-off key, and the yes key
    /// (a treat) after a good one.
    private func machineKeys(speak: Bool = false) -> [PillKey] {
        if driver.machine.keysActive { return PillKey.basic + (speak ? [.speak] : []) }
        guard machineShowsResult else { return [] }
        return machineTakesTreat ? [.yes, .waveOff] : [.waveOff]
    }

    /// The person throws Eti a treat after a finished routine: a click on the head, the yes key,
    /// or praise the open microphone heard. Only the dog moves; nothing is approved, saved or undone.
    private func reward() {
        guard pill.reward() else { return }
        Log.write("reward: treat")
    }

    /// Keys exist only while the pill needs them: an offer is on screen, or rows can be stopped.
    /// The talk key comes on top only while the pill shows the mic chip.
    private func setKeys(_ wanted: [PillKey], plainEscape: Bool = false) {
        if wanted.isEmpty {
            guard hotKeys.isActive else { return }
            hotKeys.deactivate()
            keysHeld = []
            Log.write("keys off")
        } else if wanted != keysHeld || plainEscape != usesPlainEscape {
            keysHeld = wanted
            usesPlainEscape = plainEscape
            let failed = hotKeys.activate(wanted, plainEscape: plainEscape)
            keyFailures = failed.map { "\($0.key.label) (\($0.key.meaning.lowercased())) could not be registered: error \($0.value)" }.sorted()
            Log.write(failed.isEmpty ? "keys on: \(wanted.map(\.label).joined(separator: " "))"
                                     : "keys FAILED: \(keyFailures.joined(separator: "; "))")
        }
    }

    @ObservationIgnored private var keysHeld: [PillKey] = []
    @ObservationIgnored private var usesPlainEscape = false

    private func announceOffer(_ look: PillLook) {
        var words = (look.demo ? "Eti, demo offer: " : "Eti: ") + look.text
        if let routine = look.routine {
            words += " \(routine.remainingCount == 1 ? "1 item" : "\(routine.remainingCount) items"), into \(routine.destination)."
        }
        if look.voice?.listening == true { words += " The microphone is on. Say yes or no, or click the mic to stop." }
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
        guard let routineDemo, !teach.ownsPill, !routineDemo.isOnScreen, !driver.machine.isVisible, !tableRoutine.isOnScreen else { return }
        routineDemo.play(outcome)
    }

    @ObservationIgnored private var routineStage = RoutineDemo.Stage.off
    @ObservationIgnored private var voiceSaid: String?

    private func routineChanged(_ look: PillLook?, nod: Bool) {
        guard let routineDemo else { return }
        let before = routineStage
        routineStage = routineDemo.stage
        tellDemoStory(look)
        if routineStage != before { Log.write("routine demo \(routineStage)") }
        guard let look else {
            // Over: back to whatever the real machine shows (usually nothing).
            voiceSaid = nil
            pill.show(machineLook, nod: false)
            setKeys(machineKeys(), plainEscape: machineShowsResult)
            return
        }
        pill.show(look, nod: nod)
        setKeys(routineDemo.keys, plainEscape: look.dismissable)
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

    // MARK: Telling Eti what to do

    @ObservationIgnored private var canHearKey = false

    private func listenForTalkKey() {
        canHearKey = AXIsProcessTrusted()
        heldKey.watch(watching ? talkKey : .off)
    }

    /// The talk key, from any app. With an offer on the pill the words answer it. Otherwise they are new work.
    private func talk(_ event: TalkEvent) {
        if event == .press {
            guard watching, !teach.ownsPill else { return }
            tableRoutine.endNudge()
            talkingTo = owner
            switch owner {
            case .table where tableRoutine.stage != .review && tableRoutine.candidate == nil:
                guard !tableRoutine.isBusy else { talkingTo = nil; return }     // Stop is ⌃⎋
                tableRoutine.waveOff()                                          // a result or a note makes room
                talkingTo = .tell
            case .machine where !mailVoice.micAvailable || !driver.machine.keysActive:
                if case .working = driver.machine.phase { talkingTo = nil; return }
                talkingTo = .tell
            default: break
            }
            if case .tell = talkingTo { tables?.tell(nil) }
            Log.write("talk key down")
        }
        switch talkingTo {
        case .demo(let demo): demo.talk(event)
        case .table: tableRoutine.talk(event)
        case .tell: tell.talk(event)
        case .machine: mailVoice.talk(event)
        case nil: break
        }
        if event != .press { talkingTo = nil }
    }

    private func stopTelling() {
        tables?.tell(nil)
        tell.leave()
    }

    private func tellChanged(_ look: PillLook?) {
        guard !teach.ownsPill, routineOnScreen == nil, !tableRoutine.isOnScreen else { return }
        guard let look else { return pillChanged(from: driver.machine.phase) }
        if pill.scene.face?.text != look.text, look.voice == nil { announce(look.text) }
        mailVoice.show(nil)
        pill.show(look, nod: false)
        setKeys([.waveOff])
    }

    /// Said on the pill or typed in the window. Finds the work and its table; the offer then comes from the
    /// table watcher as always. The words are never logged.
    func tellEti(_ words: String) {
        guard !teach.ownsPill, routineOnScreen == nil, !tableRoutine.isBusy else { return }
        tableRoutine.endNudge()
        if tableRoutine.isOnScreen { tableRoutine.stage == .review ? tableRoutine.withdraw() : tableRoutine.waveOff() }
        let library = habitBook.library(for: trail.log.recent())
        let work = SpokenWork(words, in: library)
        guard let tables, tables.isRunning else { return tell.say("Filling tables is off. Turn it on in Etc.") }
        guard tableDemo || AXIsProcessTrusted() else { return tell.say("Allow Accessibility in Settings first") }
        if work.what == .nothing { return stopTelling() }
        guard work.what != .unknown else {
            Log.write("told: not known work")
            return tell.say("I can’t do that yet. Teach me in Etc.")
        }
        switch ProcessMatcher.recognise(trail.log.recent(), for: work, now: Date(), in: library) {
        case .nothing:
            Log.write("told: no document for it")
            guard case .named(let all) = work.what, let one = all.first else {
                return tell.say(trail.log.recent().contains(where: \.isDocument) ? "I don’t know this document yet"
                                                                                 : "Open one of the documents first")
            }
            guard all.contains(where: \.canFinish) else { return tell.say(Self.cannot(one)) }
            tell.say(all.count == 1 ? "Open one of the \(one.items) first" : "Open one of them first")
        case .unsure(let all):
            tell.say(all.prefix(2).map(\.items).joined(separator: " or ") + "? Say which")
        case .known(let match) where !match.process.canFinish:
            tell.say(Self.cannot(match.process))
        case .known(let match):
            Log.write("told: \(match.process.id)")
            guard let document = match.document else { return }
            let process = match.process
            tell.look("Getting the table")
            Task {
                // "Log my hours" while a statement is open: not this work, so nothing is offered.
                let fits = work.names.isEmpty ? true : await Task.detached {
                    let files = ActivityLog.siblings(of: document)
                    return (try? ProcessDocuments(process: process, files: files)).map { work.fits($0.reading().rows.map(\.values)) } ?? true
                }.value
                guard self.tell.stage == .looking else { return }
                guard fits else { return self.tell.say("I can’t do that yet. Teach me in Etc.") }
                await self.bringTable(for: process, as: work)
            }
        }
    }

    private static func cannot(_ process: KnownProcess) -> String { "I know \(process.items), but can’t do them yet" }

    /// The open table, or the one this work went to last time. The person sees where it will be written.
    private func bringTable(for process: KnownProcess, as work: SpokenWork) async {
        guard let tables else { return }
        var patience = 6.0        // the front document, if it has the table
        let missing = "Open the table for \(process.items) first"
        // By its path, also when it is open: the front window may be another log by now.
        if documentFiles == nil, !tableDemo, let path = tables.file(for: process) ?? KnownTables.path(for: process) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            patience = 15         // Numbers may have to start
            guard let numbers = NSWorkspace.shared.urlForApplication(withBundleIdentifier: NumbersApp.id),
                  (try? await NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: numbers,
                                                      configuration: config)) != nil else { return tell.say(missing) }
        } else {
            let runs = !NSRunningApplication.runningApplications(withBundleIdentifier: NumbersApp.id).isEmpty
            guard tables.hasTable(for: process) || runs, await tableRoutine.bringFront() else { return tell.say(missing) }
        }
        guard tell.stage == .looking else { return }
        tables.tell(work)
        let waited = Date()
        while tell.stage == .looking, Date().timeIntervalSince(waited) < patience {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard tell.stage == .looking else { return }
        tables.tell(nil)
        tell.say(missing)
    }

    private func connectTables() {
        tables?.onLearned = { [weak self] in self?.showHabits() }
        tableRoutine.onAnswer = { [weak self] process, answer in
            guard let self, process.isLearned else { return }
            self.habitBook.answer(answer, to: process.id)
            self.showHabits()
        }
        tables?.onTold = { [weak self] offered in self?.toldWork(isOffered: offered) }
        tables?.isSpokenTo = { [weak self] in self?.tell.stage == .listening }
    }

    private func toldWork(isOffered: Bool) {
        Log.write("told: \(isOffered ? "offered" : "nothing left to fill in")")
        if !isOffered, tell.stage == .looking { tell.say("Nothing new to fill in here") }
    }

    // MARK: Table routine

    @ObservationIgnored private var tableStage = TableRoutine.Stage.off
    @ObservationIgnored private var tableSaid: String?

    /// The real table routine changed. Logged by state and counts only, never cell values.
    private func tableChanged(_ look: PillLook?, nod: Bool) {
        let before = tableStage
        tableStage = tableRoutine.stage
        tellTableStory()
        // The engine's pill text has counts only, no cell values; the item marks are states.
        let said = look.map { "\($0.text) | \($0.routine?.items.map { "\($0.state)" }.joined(separator: ",") ?? "-")" }
        if tableStage != before || said != tableSaid {
            tableSaid = said
            // A quiet line can name a column of the person's table, so it is not logged.
            Log.write("table \(tableStage) <\(tableStage == .nudge || tableStage == .note ? "" : said ?? "")>")
        }
        guard let look else {
            // Over: back to whatever the real machine shows (usually nothing).
            guard !tell.isOnScreen else { return }
            pill.show(machineLook, nod: false)
            setKeys(machineKeys(), plainEscape: machineShowsResult)
            return
        }
        tell.leave(quietly: true)                 // the offer is the answer
        pill.show(look, nod: nod)
        // A result takes plain Escape too (on the save card it means Not now). Only while it is on
        // the pill: the keys go the moment it leaves, so Escape in other apps is untouched otherwise.
        setKeys(tableRoutine.keys, plainEscape: tableRoutine.stage == .result)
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
        case .review where tableDemoWords.contains("rule") && rule == nil:
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if routine.stage == .review, self?.rule == nil { _ = self?.addRule(MemoryTableDemo.spokenRule) }
            }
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
        guard let book else { return }   // the window can appear before start(); start() reads them itself
        receipts = liveDemo.isOn ? [] : book.history      // real mail has no place on a stage
        refreshAccess()
    }

    func refreshAccess() {
        reminders = store.access()
        access.accessibility = Permissions.accessibility()
        if started, AXIsProcessTrusted() != canHearKey { listenForTalkKey() }
        access.reminders = Permissions.reminders(reminders)
        access.microphone = Permissions.microphone()
        prepareVoiceIfNeeded()
        opensAtLogin = LoginItem.isOn
        Task.detached {
            let numbers = Permissions.numbers()
            await MainActor.run { self.access.numbers = numbers }
        }
    }

    // MARK: Live demo (LiveDemo.swift)

    /// An offer is on the pill and waits for an answer.
    var isAsking: Bool { tableRoutine.stage == .review }
    var isWritingRows: Bool { tableRoutine.isBusy }
    func hasSeen(_ document: URL) -> Bool {
        trail.log.recent().contains {
            if case .document(let file, _) = $0.what { file == document.standardizedFileURL } else { false }
        }
    }

    /// The demo has its own history and rules, made up, in its own folder. The person's own files are not touched.
    func useDemoBooks(_ demo: Bool) {
        let paths = demo ? DemoFiles.freshPast(in: paths.root) : paths
        runBook = TableRunBook(url: paths.tableRuns)
        ruleBook = RuleBook(url: paths.rules)
        routineBook = RoutineBook(url: paths.learnedRoutines)
        habitBook = HabitBook(url: paths.habits)
        ownRuleBook = OwnRuleBook(url: paths.ownRules)
        savedBook = SavedRoutineBook(url: paths.learnedRoutines.deletingLastPathComponent().appendingPathComponent("saved-numbers.json"))
        tableRoutine.savedRoutines = savedBook
        tableRoutine.forgetKept()
        (story, keptStory, taughtBy) = (nil, nil, nil)
        tableRuns = runBook.all
        rule = ruleBook.rule
        reloadSavedNumbers()
        showHabits()
        ownRules = ownRuleBook.all
        switchTables(to: demo ? nil : DocumentSource.current(CommandLine.arguments))
        refreshReceipts()
        Task { await loadRoutines() }
    }

    /// The table Eti opens when it is told to do this work.
    func useDemoTable(_ path: String, for process: String) { KnownTables.saved[process] = path }

    /// Eti forgets the last scene and looks at nothing until `openStage`. false: rows are being written.
    func clearStage() -> Bool {
        guard !tableRoutine.isBusy else { return false }
        stopTelling()
        if teach.ownsPill { teach.waveOff() }
        tables?.stop()
        trail.stop()
        if tableRoutine.isOnScreen { tableRoutine.waveOff() }
        _ = ruleBook.forget()
        rule = nil
        return true
    }

    func openStage() { syncTables() }
    func sayYes() { tableRoutine.accept() }
    /// A button on the pill, or its middle. nil: no pill.
    func place(of button: LiveDemo.PillButton?) -> CGPoint? { pill.place(fromRight: button.map { $0 == .yes ? 66 : 58 }) }

    // MARK: The window: the run's story, first start, routines, login item

    static let welcomedKey = "welcomed"
    /// `--demo-table`: the engine runs on made-up tables in memory, and the window says so.
    @ObservationIgnored private let tableDemo = MemoryTableDemo.words(CommandLine.arguments) != nil

    /// Saved files Etc. may fill instead of the front Numbers document (`--document-target` or "Use files…").
    private(set) var documentFiles: DocumentSource.Spec?

    /// "Use files…": the person picks the file to fill and the files to copy from. Kept across launches.
    func chooseDocumentFiles() {
        guard !tableDemo, let spec = DocumentSource.choose() else { return }
        DocumentSource.saved = spec
        switchTables(to: spec)
    }

    /// Back to the front Numbers document. The saved choice is forgotten.
    func stopUsingDocumentFiles() {
        DocumentSource.saved = nil
        switchTables(to: nil)
    }

    private func switchTables(to spec: DocumentSource.Spec?) {
        tables?.stop()
        documentFiles = spec
        tableRoutine.bringFront = spec == nil ? { await TableRoutine.bringNumbersFront() } : { true }
        let rules = ruleBook, routines = routineBook, own = ownRuleBook
        tables = TableWatcher(source: spec.map(DocumentSource.make) ?? NumbersSource.make(), trail: trail, routine: tableRoutine,
                              limit: { rules.limit }, names: { own.names }, isOff: { $0.fromRoutine == nil && routines.isOff($0) }, habits: habitBook)
        connectTables()
        Log.write(spec == nil ? "documents: back to Numbers" : "documents: \(spec!.sources.count) source file(s)")
        syncTables()
    }

    /// The table watcher runs while Eti watches and the table routine is not paused.
    /// Stopping it takes a review that is only an offer off the pill; a run in progress finishes.
    private func syncTables() {
        watching && !tableFillPaused ? tables?.start() : tables?.stop()
        watching && !tableFillPaused && !tableDemo ? trail.start() : trail.stop()
    }

    private func tellTableStory() {
        if rule != ruleBook.rule { rule = ruleBook.rule }   // a rule said on the pill
        if let kept = tableRoutine.kept {
            let told = RunStory(table: kept.run, undoing: tableRoutine.stage == .undoing, undone: kept.undone,
                                note: kept.note, demo: tableDemo)
            if keptStory != told { keptStory = told }
            keptID = kept.id
            let record = TableRecord(id: kept.id, startedAt: kept.startedAt, run: kept.run, undone: kept.undone)
            if tableRuns.first(where: { $0.id == record.id }) != record {
                do { try runBook.put(record) } catch { Log.write("table runs: not saved, \(type(of: error))") }
                tableRuns = runBook.all
            }
            // Numbers asks explicitly. Declining Save must not create another learned item.
            if taughtBy != kept.id, !kept.run.isKnown, record.outcome == .done, !kept.undone,
               !record.document.lowercased().hasSuffix(".numbers") {
                taughtBy = kept.id
                if routineBook.learn(kept.run) { refreshLearnedRoutines() }
            }
        }
        if tableRoutine.stage == .review, let asked = tableRoutine.latest {
            let told = RunStory(table: asked.run, undoing: false, undone: false, note: nil, demo: tableDemo)
            if story != told { story = told }
            storyID = "review"
        } else if let keptStory {
            story = keptStory
            storyID = keptID
            storyDate = tableRoutine.kept?.startedAt ?? Date()
        } else if story?.source == .table {
            story = nil
        }
    }

    /// Home's title. Which apps Eti really looks at is in the strip below it (`apps`) and in Settings.
    var watchingTitle: String {
        guard watching else { return "Eti is paused" }
        return tableFillPaused && remindersPaused ? "Eti is resting" : "Eti is ready to help"
    }

    /// The work apps on this Mac: where Eti works today comes first, the rest is marked as next.
    var apps: SetupTour {
        .thisMac(watched: watchedApps, limit: 7) { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }

    /// The mail watcher needs the person. The details and the button are in Settings.
    var mailHint: String? {
        guard watching, !remindersPaused else { return nil }
        switch backend {
        case .needsAccessibility: return "Needs Accessibility ›"
        case .noRepo, .serverStopped, .watcherStopped, .failed: return "Mail is not watched ›"
        case .off, .paused, .starting, .watching: return nil
        }
    }

    private func refreshLearnedRoutines() {
        let named = Set(savedNumbers.map(\.learnedID))
        learnedRoutines = routineBook.all.filter { !named.contains($0.id) }
    }

    private func reloadSavedNumbers() {
        savedNumbers = savedBook.all
        refreshLearnedRoutines()
        globalRules = savedBook.everywhere
        localRuleSets = savedBook.unsaved
        routineError = nil
    }

    func setRoutineAutomatic(_ id: String, allowed: Bool) {
        guard savedBook.setAutomatic(id, allowed: allowed) else {
            routineError = "Could not change automatic runs. Check the switch before continuing."
            return
        }
        reloadSavedNumbers()
        tableRoutine.savedRulesChanged()
    }

    func setRoutineCopies(_ id: String, allowed: Bool) {
        guard savedBook.setCopies(id, allowed: allowed) else {
            routineError = "Could not change which workbooks use this routine."
            return
        }
        reloadSavedNumbers()
        tableRoutine.savedRulesChanged()
    }

    func removeSavedNumbers(_ id: String) {
        guard let item = savedNumbers.first(where: { $0.id == id }) else { return }
        guard savedBook.remove(id) else { routineError = "Could not remove this routine."; return }
        let duplicate = routineBook.all.contains { $0.id == item.learnedID }
        let removed = !duplicate || routineBook.forget(item.learnedID)
        reloadSavedNumbers()
        if !removed { routineError = "Routine removed. The older learned entry could not be removed." }
        tableRoutine.savedRulesChanged()
    }

    func removeSavedRule(_ text: String, id: String?) {
        guard savedBook.removeRule(text, routineID: id) else {
            routineError = "Could not remove this rule."
            return
        }
        reloadSavedNumbers()
        tableRoutine.savedRulesChanged()
    }

    // MARK: Learned routines

    func setLearned(_ routine: LearnedRoutine, on: Bool) {
        guard routineBook.set(routine.id, on: on) else { return Log.write("learned routine: not saved") }
        refreshLearnedRoutines()
        Log.write("learned routine \(on ? "on" : "off")")
        // An offer for these tables leaves the pill. Nothing was written.
        if !on, tableRoutine.stage == .review, let asked = tableRoutine.latest?.run,
           LearnedRoutine.id(of: asked) == routine.id { tableRoutine.withdraw() }
    }

    func forgetLearned(_ routine: LearnedRoutine) {
        guard routineBook.forget(routine.id) else { return Log.write("learned routine: not saved") }
        refreshLearnedRoutines()
        Log.write("learned routine forgotten")
    }

    // MARK: Work learned from typed rows

    private func showHabits() {
        habits = habitBook.all
        learnsHabits = habitBook.isOn
    }

    func setHabit(_ habit: Habit, on: Bool) {
        if !habitBook.set(habit.id, on: on) { Log.write("habit: not saved") }
        if !on { withdrawHabit(habit) }
        showHabits()
    }

    func forgetHabit(_ habit: Habit) {
        if !habitBook.forget(habit.id) { Log.write("habit: not saved") }
        withdrawHabit(habit)
        showHabits()
    }

    func learnHabits(_ on: Bool) {
        if !habitBook.learns(on) { Log.write("habits: not saved") }
        if !on { habits.forEach(withdrawHabit) }
        showHabits()
    }

    /// An offer for this work leaves the pill. Nothing was written.
    private func withdrawHabit(_ habit: Habit) {
        if tableRoutine.stage == .review, tableRoutine.offered?.id == habit.process?.id { tableRoutine.withdraw() }
    }

    // MARK: The rule and the lessons

    var lessons: [LearnedItem] { learned.filter { $0.status == "pending" || $0.status == "active" } }

    /// A sentence the person added. Eti follows one amount limit and any number of names; every other
    /// sentence is kept as a note, and the window says so. nil: saved.
    func addRule(_ text: String) -> String? {
        if let limit = AmountLimit(phrase: text) {
            guard ruleBook.keep(limit) else { return "Eti couldn’t save that." }
            rule = ruleBook.rule
        } else {
            guard text.count <= OwnRuleBook.longest else { return "That’s too long. Try one short sentence." }
            guard ownRuleBook.add(text) else { return "Eti couldn’t save that." }
            ownRules = ownRuleBook.all
        }
        Log.write("rule saved")
        savedBook.resetAllTrust()
        reloadSavedNumbers()
        tableRoutine.limitChanged()
        return nil
    }

    func forget(_ own: OwnRule) {
        guard ownRuleBook.forget(own.id) else { return }
        ownRules = ownRuleBook.all
        Log.write("own rule forgotten")
        savedBook.resetAllTrust()
        reloadSavedNumbers()
        tableRoutine.limitChanged()
    }

    /// "Add" on Routines: the person shows Eti the first one in Numbers.
    func showInNumbers() {
        if documentFiles != nil { stopUsingDocumentFiles() }
        Task { await TableRoutine.bringNumbersFront() }
    }

    func forgetRule() {
        guard ruleBook.forget() else { return }
        rule = nil
        Log.write("rule forgotten")
        savedBook.resetAllTrust()
        reloadSavedNumbers()
        tableRoutine.limitChanged()
    }

    /// The person's answer to something the brain noticed in mail.
    func answer(_ item: LearnedItem, keep: Bool) {
        let sorry = "Eti’s local brain didn’t take that answer. Try again when Mail is watched."
        guard let api = supervisor.localAPI else { historyNote = sorry; return }
        Task {
            let taken = await api.answer(learned: item.id, keep: keep)
            historyNote = taken ? nil : sorry
            Log.write("lesson \(keep ? "kept" : "forgotten") \(taken ? "ok" : "refused")")
            await loadRoutines()
        }
    }

    private func tellDemoStory(_ look: PillLook?) {
        guard let routineDemo else { return }
        if let look, let told = RunStory(demo: look, kind: routineDemo.kind, stage: routineDemo.stage) {
            if story?.source != .demo || told.phase == .asking { storyDate = Date() }
            storyID = "demo"
            if story != told { story = told }
            return
        }
        guard story?.source == .demo else { return }
        switch routineDemo.stage {
        case .undone: story?.demoUndone()
        case .off: if story?.phase == .asking { story = nil } else { story?.demoLeft() }
        default: break
        }
    }

    /// Undo in the window and the menu: the same Undo as on the pill, with the engine's checks.
    func undoRun() {
        if story?.source == .demo { routineDemo?.undo() } else { tableRoutine.undoLatest() }
    }

    /// "Start watching" on the first-start screen.
    func finishWelcome() {
        if !welcomed {
            welcomed = true
            UserDefaults.standard.set(true, forKey: Self.welcomedKey)
            // "Answer by voice?" was left off: the microphone stays off, and macOS is not asked later.
            if !answersByVoice { listenAfterOffers = false }
            watching = true
        }
        tab = .story
    }

    func isPaused(_ routine: RoutineKind) -> Bool {
        switch routine {
        case .tableFill: return tableFillPaused
        case .reminders: return remindersPaused
        }
    }

    func setPaused(_ paused: Bool, _ routine: RoutineKind) {
        Log.write("routine \(routine.rawValue) \(paused ? "paused" : "on")")
        switch routine {
        case .tableFill: tableFillPaused = paused
        case .reminders: remindersPaused = paused
        }
    }

    func setOpensAtLogin(_ on: Bool) {
        loginNote = LoginItem.set(on)
        opensAtLogin = LoginItem.isOn
        Log.write("login item \(opensAtLogin ? "on" : "off")")
    }

    /// Only prepare the local model after voice consent and macOS access. Reopening
    /// Settings must not start repeated downloads after a failure.
    func prepareVoiceIfNeeded(retry: Bool = false) {
        guard MacVoice.microphoneEnabled, listenAfterOffers, access.microphone == .allowed,
              voicePreparation == nil, !preparedVoice || retry else { return }
        preparedVoice = true
        voicePreparationNote = nil
        voiceModel = .downloading
        voicePreparation = Task { [weak self] in
            let result = await MacVoice.prepareModel()
            guard let self, !Task.isCancelled else { return }
            self.voicePreparation = nil
            Log.write("voice model \(result.rawValue)")
            guard MacVoice.microphoneEnabled, self.listenAfterOffers else { return }
            self.voiceModel = result == .ready ? .ready : .basic
            switch result {
            case .ready:
                self.tableRoutine.input?.resumeAfterModelReady()
            case .unsupported, .consentOff: break
            default: self.voicePreparationNote = "English voice model unavailable. You can still use the keys."
            }
        }
    }

    /// The person pressed "Allow…" for Numbers: macOS asks its own question (only while Numbers runs).
    func askForNumbers() {
        Task.detached {
            let numbers = Permissions.numbers(ask: true)
            await MainActor.run { self.access.numbers = numbers }
        }
    }

    /// The person pressed "Allow…" for the microphone: macOS asks for it and for speech recognition.
    func askForMicrophone() {
        guard Permissions.canAskForVoice, !askingForVoice else { return }
        MacVoice.microphoneEnabled = true
        askingForVoice = true
        Task {
            _ = await MacVoice.requestAccess()
            askingForVoice = false
            access.microphone = Permissions.microphone()
            prepareVoiceIfNeeded()
        }
    }

    /// "Answer by voice?" on the first-start screen: Eti listens after offers, and macOS allows it.
    var answersByVoice: Bool { listenAfterOffers && access.microphone == .allowed }

    /// On: listen after offers, and let macOS ask for the microphone and speech recognition if it
    /// has not yet. Off: the microphone is never used.
    func setAnswersByVoice(_ on: Bool) {
        MacVoice.microphoneEnabled = on
        guard on else {
            voicePreparation?.cancel()
            voicePreparation = nil
            preparedVoice = false
            voiceModel = .basic
            voicePreparationNote = nil
            listenAfterOffers = false
            return
        }
        switch access.microphone {
        case .allowed:
            listenAfterOffers = true
            prepareVoiceIfNeeded(retry: true)
        case .notAsked:
            listenAfterOffers = true
            askForMicrophone()
        case .denied:
            openSettings(pane: Permissions.microphonePane())   // only the person can turn it back on
        case .later:
            break
        }
    }

    func openSettings(pane: String) {
        Permissions.open(pane: pane)
    }

    /// The first lines of the menu-bar menu.
    var menuStatus: MenuStatus {
        MenuStatus(welcomed: welcomed, watching: watching, numbersOn: !tableFillPaused,
                   numbersDenied: access.numbers == .denied, mailOn: !remindersPaused,
                   apps: watchedApps, backend: backend)
    }

    /// The newest reminder Undo can still take back (for the menu-bar menu).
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
            refreshAccess()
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
