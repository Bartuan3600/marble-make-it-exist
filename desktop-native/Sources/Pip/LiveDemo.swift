import AppKit
import ApplicationServices
import Carbon.HIToolbox
import PipCore
import SwiftUI

/// The hidden stage mode: one key per scene of the film, for showing Etc. live.
///
/// ⌥-click Eti in the window's sidebar to find it. Nothing here is scripted: a scene only puts fresh, fictional files
/// on the screen, in the order a person would open them. Recognition, the offer, the rows, the checks,
/// Stop, Undo and the mail are the normal app. The yes is always the presenter's.
/// The one exception is Teach Eti, which plays its labelled preview, as in the film ("Coming next").
@MainActor
@Observable
final class LiveDemo {
    enum Scene: Int, CaseIterable, Identifiable {
        case statements = 1, invoices, habit, rule, say, party, teach

        var id: Int { rawValue }
        var key: String { "⌃⌥\(rawValue)" }
    }

    static let spokenRule = "Leave amounts over €1,000 to me"
    static let spokenWork = "Log these"
    /// Long enough for the audience to see the document before the table comes to the front.
    static let lookSeconds = 3.5
    private static let onKey = "liveDemo", beforeKey = "liveDemoBefore"

    weak var model: AppModel?
    private(set) var isOn = UserDefaults.standard.bool(forKey: LiveDemo.onKey)
    private(set) var scene: Scene?
    /// What is happening, for the presenter: on the demo page and in the menu.
    private(set) var status = ""
    private(set) var problems: [String] = []
    /// The scene waits for words. Its key, pressed again, gives Eti the same words as if typed.
    private(set) var wantsWords = false
    private(set) var keysTaken = false
    private(set) var isSettingUp = false
    @ObservationIgnored private var isPointing = false
    @ObservationIgnored private var mailWatch: Task<Void, Never>?

    @ObservationIgnored private let keys = DemoKeys()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var hidden: Set<pid_t> = []

    // MARK: On and off

    func setOn(_ on: Bool) {
        guard on != isOn, let model else { return }
        guard !model.isWritingRows else { status = "Eti is still writing. Stop it first."; return }
        isOn = on
        UserDefaults.standard.set(on, forKey: Self.onKey)
        Log.write("live demo \(on ? "on" : "off")")
        if on {
            begin()
            status = "Putting other windows away"
            run { [weak self] in
                await DemoStage.putAwayEverywhere()
                self?.status = "Ready"
            }
        } else {
            task?.cancel()
            mailWatch?.cancel()
            isSettingUp = false
            keys.stop()
            scene = nil
            status = ""
            wantsWords = false
            model.useDemoBooks(false)
            restore(model)
            for app in NSWorkspace.shared.runningApplications where hidden.contains(app.processIdentifier) { app.unhide() }
            hidden = []
            DemoStage.bringBackWindows()
        }
    }

    /// Also at launch, if it was left on.
    func begin() {
        guard isOn, let model else { return }
        keys.onKey = { [weak self] number in
            switch number {
            case DemoKeys.next: self?.next()
            case DemoKeys.again: self?.again()
            default: if let scene = Scene(rawValue: number) { self?.play(scene) } else { self?.startOver() }
            }
        }
        keysTaken = !keys.start()
        if UserDefaults.standard.dictionary(forKey: Self.beforeKey) == nil { remember(model) }
        model.useDemoBooks(true)
        model.watching = true
        model.tableFillPaused = false
        model.remindersPaused = true       // a real mail must never become an offer on stage
        model.listenAfterOffers = false    // the presenter talks all the time: only the held key listens
        DemoFiles.removeOldTakes()
        status = "Ready"
        check()
    }

    /// An empty stage: the demo's windows are closed, and Eti's made-up past is as it was.
    func startOver() {
        guard let model, isOn else { return }
        guard model.clearStage() else { status = "Eti is still writing. Stop it first."; return }
        scene = nil
        wantsWords = false
        mailWatch?.cancel()
        model.useDemoBooks(true)
        status = "Closing the last scene"
        run { [weak self] in
            await DemoStage.closeFiles()
            await DemoStage.putAwayEverywhere()
            self?.status = "Ready"
        }
    }

    /// What would go wrong on stage, in words the presenter can act on.
    func check() {
        guard let model else { return }
        model.refreshAccess()
        var found: [String] = []
        if !AXIsProcessTrusted() { found.append("Allow Accessibility in Settings. Without it Eti sees no document.") }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: NumbersApp.id) == nil { found.append("Numbers is not installed.") }
        if model.access.numbers == .denied { found.append("Allow Numbers under Privacy & Security › Automation.") }
        if !MacVoice.microphoneEnabled { found.append("Voice is off. Turn this demo off, switch on Listen after offers in Settings, then come back. Or press \(Scene.say.key) twice instead of speaking.") }
        else if model.access.microphone != .allowed { found.append("The microphone is not allowed. Press \(Scene.say.key) twice instead of speaking.") }
        if model.talkKey == .off { found.append("The talk key is off in Settings.") }
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").count
        if copies > 1 { found.append("Etc. is open \(copies) times. Quit the others.") }
        if keysTaken { found.append("Another app holds one of the scene keys. Use the menu-bar icon.") }
        if DemoFiles.source == nil { found.append("This build has no demo files. Build it with desktop-native/build.sh.") }
        problems = found
    }

    // MARK: One key for everything

    /// Scenes whose yes belongs to the show. In the others the offer itself is the point.
    private static let answered: Set<Scene> = [.statements, .habit, .say]

    /// Does what comes next: the words a scene waits for, the yes, the Undo of the first scene, or the next scene.
    /// It looks at what is on the screen, so it fits whatever the presenter did by hand or by voice in between.
    /// While something is still happening it does nothing, so a double press skips nothing.
    func next() {
        guard isOn, let model else { return }
        Log.write("live demo next: scene \(scene?.rawValue ?? 0) words=\(wantsWords) asking=\(model.isAsking) setup=\(isSettingUp) writing=\(model.isWritingRows) pointing=\(isPointing)")
        guard !isSettingUp, !model.isWritingRows, !isPointing else { return }
        watchMail()
        if let scene {
            if wantsWords { return play(scene) }
            if model.isAsking, Self.answered.contains(scene) {
                return point(at: .yes) { if model.isAsking { model.sayYes() } }
            }
            if scene == .statements, model.keptStory?.canUndo == true { return point(at: .undo) { model.undoRun() } }
            if scene == .teach, model.teach.ownsPill, model.teach.keys.contains(.yes) {
                return point(at: .yes) { model.teach.accept() }
            }
        }
        guard let following = Scene(rawValue: (scene?.rawValue ?? 0) + 1) else { status = "That was the last scene. ⌃⌥0 starts over."; return }
        play(following)
    }

    /// This scene once more, from its beginning.
    func again() {
        guard isOn, !isPointing else { return }
        wantsWords = false
        play(scene ?? .statements)
    }

    /// Shows the audience where the answer is: the pointer glides there, then the same thing happens as with the key.
    private func point(at button: PillButton, then act: @escaping @MainActor () -> Void) {
        guard let model, let pill = model.place(of: nil) else { return act() }
        isPointing = true
        Task {
            await DemoStage.glide(to: pill, seconds: 0.9)      // under the pointer the pill opens and shows its buttons
            try? await Task.sleep(for: .milliseconds(350))
            if let place = model.place(of: button) { await DemoStage.glide(to: place, seconds: 0.3) }
            try? await Task.sleep(for: .milliseconds(350))
            isPointing = false
            act()
        }
    }

    enum PillButton { case yes, undo }

    // MARK: A scene

    func play(_ next: Scene) {
        guard isOn, let model else { return }
        if wantsWords, next == scene {
            switch next {
            case .rule where model.isAsking && model.rule == nil:
                wantsWords = false
                _ = model.addRule(Self.spokenRule)
                status = "Rule given. Say yes with \(PillKey.yes.label)."
                return
            case .say where !model.isAsking:
                wantsWords = false
                status = "“\(Self.spokenWork)” typed for you"
                run { [weak self] in
                    model.tellEti(Self.spokenWork)
                    guard let self, await self.wait(20, until: { model.isAsking }) else { self?.fail("No offer came. Press \(next.key) again."); return }
                    self.status = "Eti asks. Say yes with \(PillKey.yes.label)."
                }
                return
            default: break
            }
        }
        guard model.clearStage() else { status = "Eti is still writing. Stop it first."; return }
        scene = next
        wantsWords = false
        Log.write("live demo scene \(next.rawValue)")
        watchMail()
        run { [weak self] in await self?.show(next) }
    }

    /// The draft brings Mail to the front, and macOS may bring the inbox with it. For a minute and a half after each
    /// step of the demo, every Mail window that is not the prepared mail goes back to the Dock.
    private func watchMail() {
        mailWatch?.cancel()
        mailWatch = Task {
            let end = Date().addingTimeInterval(90)
            while !Task.isCancelled, Date() < end {
                DemoStage.keepInboxAway()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        let last = task
        last?.cancel()
        isSettingUp = true
        task = Task {
            await last?.value          // two scenes never move windows at the same time
            guard !Task.isCancelled else { return }
            await work()
            if !Task.isCancelled { isSettingUp = false }
        }
    }

    private func show(_ scene: Scene) async {
        guard let model else { return }
        status = "Setting up"
        hidden.formUnion(DemoStage.clearScreen())
        await DemoStage.closeFiles()
        guard !Task.isCancelled else { return }

        if scene == .teach {
            model.openStage()
            model.tab = .story
            DemoStage.showWindow()
            model.teach.waveOff()
            model.teach.live = false
            model.teach.playDemo()
            status = "Teach Eti preview, made-up steps. Say that it comes next."
            return
        }
        guard let files = DemoFiles.newTake(scene) else { return fail("The demo files could not be copied.") }
        if let process = files.process { model.useDemoTable(files.log.path, for: process) }

        // Telling Eti opens the table by itself. In every other scene the person has it open already.
        if scene != .say {
            guard await DemoStage.open(files.log, in: NumbersApp.id, .table) else { return fail("Numbers did not open the table.") }
        }
        guard await DemoStage.open(files.document, in: DemoStage.preview, .document) else { return fail("Preview did not open the PDF.") }
        guard !Task.isCancelled else { return }
        model.openStage()
        guard await wait(10, until: { model.hasSeen(files.document) }) else { return fail("Eti did not see the PDF. Check Accessibility.") }
        if scene == .say {
            wantsWords = true
            status = "Hold \(model.talkKey.label) and say “\(Self.spokenWork)”. Too loud? Press \(scene.key) again."
            return
        }
        try? await Task.sleep(for: .seconds(Self.lookSeconds))
        guard !Task.isCancelled, await DemoStage.bringForward(files.log, in: NumbersApp.id) else { return }

        if scene == .party {
            let spoke = await wait(6, until: { model.isAsking })
            guard !Task.isCancelled else { return }
            status = spoke ? "Unexpected offer. Send Eti away with \(PillKey.waveOff.label)." : "Quiet, as it should be."
            return
        }
        guard await wait(15, until: { model.isAsking }) else { return fail("No offer came. Press \(scene.key) again.") }
        wantsWords = scene == .rule
        status = scene == .rule
            ? "Hold \(model.talkKey.label) and say “\(Self.spokenRule)”. Too loud? Press \(scene.key) again."
            : "Eti asks. Say yes with \(PillKey.yes.label)."
    }

    private func fail(_ words: String) {
        guard !Task.isCancelled else { return }
        status = words
        Log.write("live demo: \(words)")
    }

    private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !Task.isCancelled {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return false
    }

    // MARK: The person's own settings, put back when the demo ends

    private func remember(_ model: AppModel) {
        UserDefaults.standard.set([
            "watching": model.watching, "tableFillPaused": model.tableFillPaused, "remindersPaused": model.remindersPaused,
            "listenAfterOffers": model.listenAfterOffers, "tables": KnownTables.saved,
        ] as [String: Any], forKey: Self.beforeKey)
    }

    private func restore(_ model: AppModel) {
        let before = UserDefaults.standard.dictionary(forKey: Self.beforeKey) ?? [:]
        KnownTables.saved = before["tables"] as? [String: String] ?? [:]
        if let was = before["listenAfterOffers"] as? Bool { model.listenAfterOffers = was }
        if let was = before["remindersPaused"] as? Bool { model.remindersPaused = was }
        if let was = before["tableFillPaused"] as? Bool { model.tableFillPaused = was }
        if let was = before["watching"] as? Bool { model.watching = was }
        UserDefaults.standard.removeObject(forKey: Self.beforeKey)
    }
}

extension LiveDemo.Scene {
    var title: String {
        switch self {
        case .statements: return "It recognises the work, one yes, across apps"
        case .invoices: return "Other work, too"
        case .habit: return "It learns from what you do"
        case .rule: return "Your rules"
        case .say: return "Just say it"
        case .party: return "The office party: Eti stays quiet"
        case .teach: return "Coming next: Teach Eti"
        }
    }

    /// What the presenter does.
    @MainActor var cue: String {
        let yes = PillKey.yes.label, stop = PillKey.waveOff.label
        switch self {
        case .statements:
            return "A commission statement, then the log. Show why with \(PillKey.why.label), say yes with \(yes). Four rows, then the mail. "
                + "\(stop) stops between rows. Undo is on the pill for 30 seconds."
        case .invoices: return "A supplier invoice, then its own log. Same plan, two rows."
        case .habit: return "A delivery note. Nobody built this in: Eti learned it from rows typed by hand. The card says on how many days. Five rows."
        case .rule: return "Hold the talk key during the offer: “\(LiveDemo.spokenRule)”. Two of the four rows stay with you. Or press \(key) again."
        case .say: return "Only the statement is open. Hold the talk key: “\(LiveDemo.spokenWork)”. Eti opens the log itself. Or press \(key) again."
        case .party: return "This PDF mentions commission twice. No offer comes."
        case .teach: return "Opens Home and plays the preview with made-up steps."
        }
    }
}

// MARK: The files

/// Fictional PDFs and empty logs from the app bundle. Every scene gets its own copy of the log, so
/// nothing is left over from the scene before and the same work is new work to Eti.
enum DemoFiles {
    struct Take {
        let document: URL
        let log: URL
        /// Known work whose table this is. nil: work that is not built in.
        let process: String?
    }

    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Etc Live Demo", isDirectory: true)

    static var source: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/live-demo", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func newTake(_ scene: LiveDemo.Scene) -> Take? {
        guard let source else { return nil }
        let folder: String, log: String, name: String
        var process: String?
        switch scene {
        case .invoices: (folder, log, name, process) = ("invoices", "Invoice log.numbers", "INV-301.pdf", "supplier-invoices")
        case .habit: (folder, log, name) = ("delivery-notes", "Goods in.numbers", "DN-201 Birch Logistics.pdf")
        case .party: (folder, log, name) = ("statements", "Commission log.numbers", "Office party notes.pdf")
        default: (folder, log, name, process) = ("statements", "Commission log.numbers", "Nordlicht.pdf", "commission-statements")
        }
        let files = FileManager.default
        do {
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            let documents = root.appendingPathComponent(folder, isDirectory: true)
            if !files.fileExists(atPath: documents.path) {
                try files.copyItem(at: source.appendingPathComponent(folder), to: documents)
            }
            let time = Int(Date().timeIntervalSince1970 * 10)
            let take = root.appendingPathComponent("take-\(time)", isDirectory: true)
            try files.createDirectory(at: take, withIntermediateDirectories: true)
            let copy = take.appendingPathComponent(log)
            try files.copyItem(at: source.appendingPathComponent(log), to: copy)
            return Take(document: documents.appendingPathComponent(name), log: copy, process: process)
        } catch {
            Log.write("live demo: files, \(type(of: error))")
            return nil
        }
    }

    /// Eti's made-up past: runs, learned work, taught routines and rules. Copied fresh, so each demo begins the same.
    static func freshPast(in support: URL) -> AppPaths {
        let past = AppPaths(root: support.appendingPathComponent("live-demo", isDirectory: true))
        let files = FileManager.default
        try? files.removeItem(at: past.root)
        try? files.createDirectory(at: past.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for file in [past.tableRuns, past.learnedRoutines, past.habits, past.ownRules] {
            guard let source else { break }
            try? files.copyItem(at: source.appendingPathComponent(file.lastPathComponent), to: file)
        }
        return past
    }

    /// Only this demo's own copies, and the PDFs, which come back fresh. Not during a session: Numbers may
    /// still be saving a log that was just closed.
    static func removeOldTakes() {
        guard NSWorkspace.shared.runningApplications.allSatisfy({ !NumbersApp.ids.contains($0.bundleIdentifier ?? "") }) else { return }
        for url in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent.hasPrefix("take-") || ["statements", "invoices", "delivery-notes"].contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: The screen

/// Opens, places and closes the demo's windows. Uses the two permissions Eti already has.
@MainActor
enum DemoStage {
    enum Place { case table, document }

    static let preview = "com.apple.Preview"
    private static let mine = DemoFiles.root.standardizedFileURL.path + "/"

    /// Windows this demo put into the Dock, to bring back when it ends.
    private static var shelved: [AXUIElement] = []

    static func bringBackWindows() {
        for window in shelved { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        shelved = []
    }

    /// Hides every other app, and Etc.'s own window. Mail, Numbers and Preview stay in use, so their other
    /// windows go to the Dock: nobody should read an inbox or a private file. Returns what it hid.
    static func clearScreen() -> Set<pid_t> {
        var hidden: Set<pid_t> = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            let id = app.bundleIdentifier ?? ""
            guard id != Bundle.main.bundleIdentifier else { continue }
            let stays = id == preview || NumbersApp.ids.contains(id)
            if stays || id == mail { putAway(app) }
            if stays { continue }
            if !app.isHidden, app.hide() { hidden.insert(app.processIdentifier) }
        }
        homeWindow?.orderOut(nil)
        return hidden
    }

    private static let mail = "com.apple.mail"

    private static func putAway(_ app: NSRunningApplication, except keeps: (AXUIElement) -> Bool = { _ in false }) {
        for window in windows(of: app) where document(of: window)?.path.hasPrefix(mine) != true && !keeps(window)
            && (value(window, kAXMinimizedAttribute) as? Bool) == false {
            if AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                shelved.append(window)
            }
        }
    }

    /// The titles of prepared mails: "4 commission statements logged for Nov 2026".
    static func keepInboxAway() {
        guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == mail else { return }
        putAway(front) { (value($0, kAXTitleAttribute) as? String)?.contains(" logged") == true }
    }

    /// Accessibility only lists windows on the desktop in view. Before the show, each app that the demo uses comes
    /// to the front once, so that its windows on other desktops go to the Dock too.
    static func putAwayEverywhere() async {
        for id in [mail, preview] + NumbersApp.ids {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                app.unhide()
                NSApp.yieldActivation(to: app)
                app.activate()
                for _ in 0..<8 {
                    try? await Task.sleep(for: .milliseconds(150))
                    putAway(app)
                }
                if id == mail { app.hide() }
            }
        }
        if let homeWindow, homeWindow.isVisible { showWindow() }
    }

    private static var homeWindow: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("home") == true } }

    static func showWindow() {
        NSApp.activate()
        if let homeWindow { homeWindow.makeKeyAndOrderFront(nil) } else { NSWorkspace.shared.open(Bundle.main.bundleURL) }
    }

    /// Opens the file and puts its window in its place. false: no window in time.
    static func open(_ file: URL, in app: String, _ place: Place) async -> Bool {
        guard await launch(file, in: app) else { return false }
        for _ in 0..<130 {                       // Numbers may have to start first
            if Task.isCancelled { return false }
            if let window = window(of: file, in: app) {
                move(window, to: place)
                return true
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return false
    }

    static func bringForward(_ file: URL, in app: String) async -> Bool { await launch(file, in: app) }

    private static func launch(_ file: URL, in app: String) async -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        return (try? await NSWorkspace.shared.open([file], withApplicationAt: url, configuration: config)) != nil
    }

    /// Closes only this demo's own windows. Numbers saves and closes its logs itself: its close button could ask.
    static func closeFiles() async {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: preview) {
            for window in windows(of: app) where document(of: window)?.path.hasPrefix(mine) == true {
                if let button = value(window, kAXCloseButtonAttribute), CFGetTypeID(button) == AXUIElementGetTypeID() {
                    AXUIElementPerformAction(unsafeDowncast(button, to: AXUIElement.self), kAXPressAction as CFString)
                }
            }
        }
        guard NumbersApp.ids.contains(where: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }) else { return }
        await tellNumbers(closeScript, mine)
    }

    private static func tellNumbers(_ text: String, _ folder: String) async {
        let script = NumbersApp.script(text)
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-l", "JavaScript", "-e", script, folder]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if process.isRunning { process.terminate() } }
            process.waitUntilExit()
        }.value
    }

    private static let closeScript = #"""
    function run(argv) {
        const app = Application('com.apple.Numbers')
        const all = app.documents()
        for (let i = all.length - 1; i >= 0; i--) {
            try {
                const file = all[i].file()
                if (file && file.toString().startsWith(argv[0])) all[i].close({saving: 'yes'})
            } catch (e) {}
        }
    }
    """#

    // MARK: The pointer

    /// Moves the real pointer there, slow at both ends.
    static func glide(to end: CGPoint, seconds: Double) async {
        guard let start = CGEvent(source: nil)?.location else { return }
        let steps = max(1, Int(seconds * 60))
        for step in 1...steps {
            let t = Double(step) / Double(steps), eased = t * t * (3 - 2 * t)
            let at = CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    // MARK: Windows

    /// The same places as in the film, as parts of the screen, so they also fit a projector.
    private static func move(_ window: AXUIElement, to place: Place) {
        guard let screen = NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        let wide = place == .table ? min(area.width * 0.78, 1400) : min(area.width * 0.56, 900)
        let high = area.height * (place == .table ? 0.84 : 0.9)
        // Accessibility counts from the top left of the first screen.
        var origin = CGPoint(x: area.midX - wide / 2, y: screen.frame.maxY - area.maxY + 12)
        var size = CGSize(width: wide, height: high)
        guard let at = AXValueCreate(.cgPoint, &origin), let big = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, at)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, big)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, at)
    }

    private static func window(of file: URL, in app: String) -> AXUIElement? {
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: app) {
            if let found = windows(of: running).first(where: { document(of: $0) == file.standardizedFileURL }) { return found }
        }
        return nil
    }

    private static func windows(of app: NSRunningApplication) -> [AXUIElement] {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        let all = value(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
        for window in all { AXUIElementSetMessagingTimeout(window, 0.25) }   // a busy app must not stop the Next key
        return all
    }

    private static func document(of window: AXUIElement) -> URL? {
        (value(window, kAXDocumentAttribute) as? String).flatMap(URL.init(string:))?.standardizedFileURL
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success ? raw : nil
    }
}

// MARK: The keys

/// Page Down does what comes next and Page Up plays the scene again: the two keys a presentation clicker sends
/// (fn ↓ and fn ↑ on a MacBook). ⌃⌥→ and ⌃⌥← do the same. ⌃⌥1 to ⌃⌥7 play a scene, ⌃⌥0 starts over.
/// Registered only while the live demo is on.
final class DemoKeys {
    var onKey: ((Int) -> Void)?
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x4554_4344   // "ETCD"
static let next = 20, again = 21
    private static let chord = controlKey | optionKey
    private static let all: [(number: Int, code: Int, modifiers: Int)] =
        [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7]
            .enumerated().map { ($0.offset, $0.element, chord) }
        + [(next, kVK_PageDown, 0), (again, kVK_PageUp, 0), (next, kVK_RightArrow, chord), (again, kVK_LeftArrow, chord)]

    /// false: macOS refused at least one key.
    func start() -> Bool {
        guard refs.isEmpty else { return true }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard status == noErr, id.signature == DemoKeys.signature else { return OSStatus(eventNotHandledErr) }
                let keys = Unmanaged<DemoKeys>.fromOpaque(userData).takeUnretainedValue()
                let number = Int(id.id) % 100
                DispatchQueue.main.async { keys.onKey?(number) }
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        for (index, key) in Self.all.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(key.number + index * 100))
            if RegisterEventHotKey(UInt32(key.code), UInt32(key.modifiers), id, GetApplicationEventTarget(), 0, &ref) == noErr,
               let ref { refs.append(ref) }
        }
        return refs.count == Self.all.count
    }

    func stop() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs = []
    }
}

// MARK: The page

/// For the presenter, before going on stage.
struct LiveDemoView: View {
    let model: AppModel

    var body: some View {
        let demo = model.liveDemo
        Page(title: "Live demo") {
            VStack(alignment: .leading, spacing: 18) {
                Line(label: demo.isOn ? "On" : "Off", detail: "Fictional files, the real Eti. Your rules and history are set aside until you turn this off.") {
                    HoneySwitch(label: "Live demo", isOn: Binding(get: { demo.isOn }, set: { demo.setOn($0) }))
                }
                if demo.isOn {
                    VStack(alignment: .leading, spacing: 4) {
                        PanelTitle(demo.status)
                        ForEach(demo.problems, id: \.self) { Text("• " + $0).font(Theme.body()) }
                    }
                    Line(label: "Next", detail: "The only key you need. It sets up a scene, gives Eti the words, says yes, takes it back and goes on. "
                         + "A clicker works, so does fn ↓. Page Up (fn ↑) plays the scene again.") {
                        HStack(spacing: 10) {
                            KeyChip(label: "Page Down")
                            QuietButton(title: "Next") { demo.next() }
                        }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(LiveDemo.Scene.allCases) { scene in
                            Line(label: scene.title, detail: scene.cue) {
                                HStack(spacing: 10) {
                                    KeyChip(label: scene.key)
                                    QuietButton(title: "Play") { demo.play(scene) }
                                }
                            }
                        }
                        Line(label: "Start over", detail: "Closes the demo’s files and puts Eti’s sample history back as it was.") {
                            HStack(spacing: 10) {
                                KeyChip(label: "⌃⌥0")
                                QuietButton(title: "Clear") { demo.startOver() }
                            }
                        }
                    }
                    Quiet("A scene hides your other apps and puts other Mail, Numbers and Preview windows in the Dock until you turn this off. The prepared mail shows the sender "
                          + "set in Mail, so check that account first, and turn on Do Not Disturb.")
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
        }
        .onAppear { if demo.isOn { demo.check() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if demo.isOn { demo.check() }
        }
    }
}
