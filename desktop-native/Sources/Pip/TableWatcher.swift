import AppKit
import Foundation
import PipCore

/// Where the tables live: one document, one sheet, its tables by name.
struct TablePlace: Equatable, Sendable, Decodable {
    let path: String
    let sheet: String
    let tables: [String]
}

/// One source table, the table the person types into, and the source's ID column.
struct TablePair: Sendable {
    let source: any TableReader
    let table: any TableWriter
    let key: String
    /// One initial review is allowed for a full table with a proven example.
    var demonstratedFull = false
}

/// How the watcher reaches the tables: the front Numbers document, or the made-up `--demo-table`.
struct TableSource {
    /// Look at all. For Numbers: only while Numbers is the front app.
    var isActive: @MainActor () -> Bool
    /// Blocking. Called off the main thread.
    var locate: @Sendable () -> TablePlace?
    /// Blocking. Called off the main thread, only when the place changed.
    var pairs: @Sendable (TablePlace) -> [TablePair]
    /// The tables that could be filled, for work Eti knows. Blocking. Called off the main thread, with `pairs`.
    var open: @Sendable (TablePlace) -> [OpenTable] = { _ in [] }
    /// Explicit Numbers bindings take precedence over the bounded search for examples.
    var matchingPairs: (@Sendable (TablePlace, [SavedRoutine]) -> [TablePair])? = nil
}

/// Finds the tables to watch and forwards every change to PipCore's engine (`TableBatch.observe`).
///
/// PipCore needs "a selected source, unique ID column and destination" and has no workbook discovery,
/// so this is the thin glue that picks them, read-only, on the active sheet of the front saved Numbers
/// document (`NumbersSource`):
/// - prefer an exact demonstrated transfer, else a single unfinished destination;
/// - every other table that reads cleanly and has no empty row is a source (at most three);
/// - a source's key is its leftmost column whose values are all filled and unique.
/// A full destination must have a proven mapping before offering to append rows.
@MainActor
final class TableWatcher {
    private struct Watch {
        let pair: TablePair
        var batch: TableBatch
    }

    static let interval = 1.0
    nonisolated static let maxSources = 3
    /// Seconds without a key before Eti says that it noticed something.
    static let typingPause = 2.0

    private let source: TableSource
    private let routine: TableRoutine
    private var task: Task<Void, Never>?
    private var place: TablePlace?
    private var watches: [Watch] = []
    private var lastClassified = Date.distantPast
    private var focusTask: Task<Void, Never>?
    private var activationEpoch: UInt64 = 0

    /// The person's saved limit, read by the engine at every new offer.
    private let limit: @Sendable () -> AmountLimit?
    /// The names whose rows the person keeps, read by the engine at every new offer.
    private let names: @Sendable () -> [String]
    /// The person switched this learned routine off: no offer for its tables.
    private let isOff: @Sendable (TableRun) -> Bool
    /// Work Eti recognises from the last minute. An explicit request takes priority.
    private let known: KnownWork
    private var hasOpenTable = false
    private var lastAmbiguous: TablePlace?
    private var missingLocation = false
    /// What became of work the person told Eti to do. true: it is offered now. false: nothing is left to fill in.
    var onTold: (Bool) -> Void = { _ in }
    /// Eti learned a kind of work from the person's own rows, or saw it once more.
    var onLearned: () -> Void = {}
    /// The person is speaking to Eti right now. An offer would cut them off, so it waits.
    var isSpokenTo: () -> Bool = { false }

    init(source: TableSource, trail: ActivityTrail, routine: TableRoutine, limit: @escaping @Sendable () -> AmountLimit?,
         names: @escaping @Sendable () -> [String], isOff: @escaping @Sendable (TableRun) -> Bool,
         habits: HabitBook = HabitBook(url: nil)) {
        self.source = source
        self.limit = limit
        self.names = names
        self.isOff = isOff
        self.routine = routine
        known = KnownWork(trail: trail, habits: habits, limit: limit, names: names, savedRoutines: routine.savedRoutines)
        routine.canListen = { [weak self] in
            guard let self else { return false }
            return self.isRunning && self.source.isActive()
        }
        routine.onFinished = { [weak self] batch in self?.renew(batch) }
    }

    var isRunning: Bool { task != nil }

    func start() {
        guard task == nil else { return }
        Log.write("tables: watching")
        focusTask = Task { [weak self] in
            let events = NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didActivateApplicationNotification)
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                // During activation the workspace snapshot can still name the previous app.
                // Trust the notification identity, and discard already superseded events.
                guard let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                    if !self.source.isActive() { self.routine.leftVoiceWindow(reason: "unknownActivation") }
                    continue
                }
                if NumbersApp.ids.contains(app.bundleIdentifier ?? "") { continue }
                if !app.isActive && self.source.isActive() { continue }
                guard self.place?.path.lowercased().hasSuffix(".numbers") == true else { continue }
                self.activationEpoch &+= 1
                self.routine.leftVoiceWindow(reason: "otherAppActivated")
            }
        }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                let waits = self?.known.wanted != nil
                try? await Task.sleep(for: .seconds(waits ? 0.3 : Self.interval))
            }
        }
    }

    /// The person told Eti to do this. It is offered as soon as its table is in front. nil: no longer.
    func tell(_ work: SpokenWork?) { known.want(work) }
    func hasTable(for process: KnownProcess) -> Bool { known.hasTable(for: process) }
    /// The Numbers document with that table, as it was last in front. It may be closed by now.
    func file(for process: KnownProcess) -> String? {
        guard let path = place?.path, path.hasSuffix(".numbers"), hasTable(for: process),
              FileManager.default.fileExists(atPath: path) else { return nil }
        return path
    }

    /// A switched-away run must not resume after the person pauses Watching.
    func stop() {
        guard let task else { return }
        focusTask?.cancel()
        focusTask = nil
        routine.leftVoiceWindow(reason: "watchingStopped")
        if routine.stage == .working { routine.waveOff() }
        task.cancel()
        self.task = nil
        place = nil
        watches = []
        known.forget()
        hasOpenTable = false
        routine.withdraw()
        Log.write("tables: paused")
    }

    private func makeBatch(_ pair: TablePair) -> TableBatch {
        TableBatch(table: pair.table, source: pair.source, key: pair.key,
                   savedRoutines: place?.path.lowercased().hasSuffix(".numbers") == true ? routine.savedRoutines : nil,
                   discoverSavedKey: true, limit: limit, names: names)
    }

    /// A finished run leaves its batch done. A fresh batch on the same tables can learn again.
    private func renew(_ batch: TableBatch) {
        known.lookAfresh()
        guard let index = watches.firstIndex(where: { $0.batch === batch }) else { return }
        let pair = watches[index].pair
        let fresh = makeBatch(pair)
        // Preserve the quiet snapshot across Undo, but let the normal tick deliver
        // the first saved offer if more rows arrived while the receipt was up.
        Task {
            await fresh.inheritQuiet(from: batch)
            guard let current = watches.firstIndex(where: { $0.batch === batch }) else { return }
            watches[current].batch = fresh
        }
    }

    private func tick() async {
        guard !isSpokenTo() else { return }
        guard source.isActive() else {
            routine.leftVoiceWindow(reason: "appInactive")
            guard routine.canObserve else { return }
            await known.glance()
            guard !Task.isCancelled else { return }
            say()
            return
        }
        guard routine.canObserve || routine.watchingVoiceWindow else { return }
        let locate = source.locate
        let epoch = activationEpoch
        let prompt = routine.latest?.run.id
        let stage = routine.stage
        let found = await Task.detached { locate() }.value
        guard !Task.isCancelled, !isSpokenTo(), epoch == activationEpoch else { return }
        guard source.isActive() else {
            routine.leftVoiceWindow(reason: "inactiveDuringLookup")
            return
        }
        // A failed Apple Event cannot prove that the window is still active.
        // Cut the mic immediately but keep the approval identity for a retry.
        if found == nil, place != nil, !missingLocation {
            missingLocation = true
            routine.leftVoiceWindow(reason: "locationUnavailable")
            return
        }
        missingLocation = found == nil
        let sameWindow = found != nil && found?.path == place?.path && found?.sheet == place?.sheet
        if !sameWindow {
            routine.leftVoiceWindow(reason: "documentChanged")
            if routine.stage == .result, routine.candidate != nil { routine.waveOff() }
        } else if prompt == routine.latest?.run.id, stage == routine.stage {
            routine.returnedToVoiceWindow()
        }
        guard routine.canObserve else { return }
        // A changing selection can reorder the Apple Event enumeration. A new
        // unrelated table must not tear down the microphone on a stable review.
        let changedTables = Set(found?.tables ?? []) != Set(place?.tables ?? [])
        let rescan = changedTables && routine.reviewID == nil
        if (!sameWindow && found != place) || rescan ||
           (found != nil && watches.isEmpty && routine.reviewID == nil &&
            Date().timeIntervalSince(lastClassified) > (hasOpenTable ? 4 : 2)) {
            await settle(on: found)
            return
        }
        await learn()
        guard !Task.isCancelled, !routine.isBusy else { return }
        // A visible offer owns its batch. Re-check it even if the original
        // signal expired, and prefer a just-typed example over passive file work.
        if routine.reviewID != nil, known.wanted == nil || routine.hasRoutinePrompt {
            await routine.refreshReview(isOff: isOff)
            return
        }
        if known.wanted == nil {
            await observePairs()
            guard !Task.isCancelled, routine.canObserve, routine.reviewID == nil else { return }
        }
        if !routine.hasRoutinePrompt, let work = await known.recognise() {
            guard !Task.isCancelled, routine.canObserve, !routine.isBusy, !routine.hasRoutinePrompt else { return }
            if let review = await work.batch.observe(), review.phase == .review {
                if let shown = routine.batch, shown !== work.batch, routine.stage == .review {
                    guard work.wasTold else { return }
                    routine.withdraw(reason: "newSpokenWork")
                }
                Log.write("tables: known work, review of \(review.preview.rows.count) row(s)")
                routine.offer(review, from: work.batch, as: work)
                if work.wasTold, routine.batch === work.batch {
                    known.want(nil)
                    onTold(true)
                    if let change = work.change { routine.change(change) }
                }
            } else {
                if let summary = await work.batch.nothingLeftSummary { routine.nudge(summary) }
                if work.wasTold {
                    known.want(nil)
                    onTold(false)
                }
            }
        }
        guard !Task.isCancelled else { return }
        say()
    }

    /// A row the person finished from an open document. Never while Eti's own rows are on the pill.
    private func learn() async {
        guard routine.stage == .off || routine.stage == .nudge else { return known.lookAfresh() }
        switch await known.learn() {
        case .nothing: break
        case .first:
            Log.write("habits: understood one row")
            routine.endNudge()                        // "I can't finish this yet" is no longer true
            routine.nudge("I saw how. Do one more and I’ll offer the rest.")
        case .ready(let habit):
            Log.write("habits: \(habit.byHand) by hand")
            onLearned()
        }
    }

    /// Something Eti noticed and cannot do: one quiet line, never over another offer and never while the person types.
    private func say() {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        if let line = known.line(free: routine.canNudge && idle > Self.typingPause) { routine.nudge(line.text) }
    }

    /// A new document, sheet or set of tables: pick the pairs again and take a baseline of each.
    private func settle(on found: TablePlace?) async {
        routine.withdraw(reason: "newSheet")
        place = found
        lastClassified = Date()
        guard let found else {
            if !watches.isEmpty { Log.write("tables: none") }
            watches = []
            known.open([])
            hasOpenTable = false
            return
        }
        let pairs = source.pairs
        let open = source.open
        let matching = source.matchingPairs, maxSources = Self.maxSources
        let saved = routine.savedRoutines?.all ?? []
        let (chosen, tables) = await Task.detached {
            let selected = matching?(found, saved) ?? Array(pairs(found).prefix(maxSources))
            return (selected, open(found))
        }.value
        guard !Task.isCancelled, place == found else { return }
        known.open(tables)
        hasOpenTable = !tables.isEmpty
        watches = chosen.map { pair in
            Watch(pair: pair, batch: makeBatch(pair))
        }
        Log.write("tables: \(found.tables.count) on the sheet, \(watches.count) source(s) to learn from")
        await observePairs(initial: true)
        if watches.isEmpty, found.tables.count > 1, source.matchingPairs != nil,
           lastAmbiguous != found, routine.canNudge {
            lastAmbiguous = found
            routine.nudge("Show me one complete row in the log, including its ID.")
        }
    }

    private func observePairs(initial: Bool = false) async {
        for watch in watches where routine.plan == nil {
            guard !Task.isCancelled, routine.canObserve else { return }
            if routine.reviewID != nil, routine.batch !== watch.batch { continue }
            let observed = initial && watch.pair.demonstratedFull
                ? await watch.batch.prepare() : await watch.batch.observe()
            guard let review = observed, review.phase == .review else {
                if let summary = await watch.batch.nothingLeftSummary, !Task.isCancelled {
                    routine.nudge(summary)
                }
                continue
            }
            guard !Task.isCancelled, routine.canObserve, !isOff(review) else {
                await watch.batch.stop(review.id)
                continue
            }
            Log.write("tables: review of \(review.preview.rows.count) row(s)")
            routine.offer(review, from: watch.batch)
        }
    }
}

// MARK: Numbers

enum NumbersSource {
    static var bundleID: String { NumbersApp.id }

    static func make() -> TableSource {
        TableSource(
            isActive: { NumbersApp.ids.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") },
            locate: { locate() },
            pairs: { pairs(at: $0) },
            open: { open(at: $0) },
            matchingPairs: { pairs(at: $0, saved: $1) })
    }

    /// Known file work can append to a full log. Do not select the first of
    /// several indistinguishable destinations with the same headers.
    static func open(at place: TablePlace) -> [OpenTable] {
        let file = URL(fileURLWithPath: place.path), id = bundleID
        let tables = place.tables.prefix(8).compactMap { name -> (NumbersDocument, TableState)? in
            guard let doc = try? NumbersDocument(file: file, sheet: place.sheet, table: name),
                  let state = try? doc.read() else { return nil }
            return (doc, state)
        }
        let targets = choose(tables).map { $0.table }
        return tables.compactMap { doc, state in
            let same = tables.filter { $0.1.headers == state.headers }
            if same.count > 1 {
                guard !targets.isEmpty, let target = choose(same.map { ($0.1.table, $0.1) }).first,
                      target.table == state.table else { return nil }
            }
            return OpenTable(table: doc, name: state.table, headers: state.headers, bundleID: id)
        }
    }

    /// Names only: the front saved document, its active sheet and that sheet's tables. No cell is read here.
    /// The path is always the open front document's own `file()`, never an assumed location: a
    /// workbook saved to one folder may be open from another (for example iCloud).
    static func locate() -> TablePlace? {
        guard let data = run(script: locateScript), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(TablePlace.self, from: data)
    }

    /// Discover each named pair once, including pairs beyond the ordinary scan
    /// limit. A possible copy is only a reason to read: the engine requires an
    /// empty target, exact schemas and one unambiguous routine before offering.
    static func bindings(at place: TablePlace, saved: [SavedRoutine]) -> [SavedRoutine] {
        let path = URL(fileURLWithPath: place.path).standardizedFileURL.path
        let available = Set(place.tables)
        let candidates = saved.filter { routine in
            (routine.document == path || routine.allowsCopies) &&
            routine.document.lowercased().hasSuffix(".numbers") &&
            routine.sourceDocument == routine.document && routine.sheet == place.sheet &&
            routine.sourceSheet == routine.sheet && available.contains(routine.sourceTable) &&
            available.contains(routine.table)
        }
        let ordered = candidates.filter { $0.document == path } + candidates.filter { $0.document != path }
        var seen = Set<[String]>()
        return ordered.filter { seen.insert([$0.sourceTable, $0.table]).inserted }
    }

    static func pairs(at place: TablePlace, saved: [SavedRoutine] = []) -> [TablePair] {
        let file = URL(fileURLWithPath: place.path)
        let candidates = bindings(at: place, saved: saved)
        let bound = candidates.compactMap { routine -> TablePair? in
            guard let source = try? NumbersDocument(file: file, sheet: place.sheet, table: routine.sourceTable),
                  let table = try? NumbersDocument(file: file, sheet: place.sheet, table: routine.table) else { return nil }
            return TablePair(source: source, table: table, key: routine.key)
        }
        // The adapter and TableBatch validate each exact binding when observed.
        // Discovery limits, blank-row guesses and other tables never displace it.
        var read: [(doc: NumbersDocument, state: TableState)] = []
        var failures = Set<String>()
        for name in place.tables.prefix(8) {
            do {
                let doc = try NumbersDocument(file: file, sheet: place.sheet, table: name)
                read.append((doc, try doc.read()))
            } catch {
                failures.insert(NumbersDocument.diagnostic(error))
            }
        }
        if !failures.isEmpty { Log.write("tables: unreadable " + failures.sorted().joined(separator: ", ")) }
        let learned = choose(read.map { ($0.state.table, $0.state) }, excluding: candidates)
        return bound + learned.prefix(TableWatcher.maxSources).compactMap { pair in
            guard let source = read.first(where: { $0.state.table == pair.source }),
                  let target = read.first(where: { $0.state.table == pair.table }) else { return nil }
            let full = target.state.rows.last?.allSatisfy { !$0.isEmpty } == true
            return TablePair(source: source.doc, table: target.doc, key: pair.key,
                             demonstratedFull: full && TableBatch.canLearn(source: source.state, target: target.state, key: pair.key))
        }
    }

    /// The choice itself, on what was read. Shared with the made-up tables of `--demo-table`.
    static func choose<T>(_ tables: [(T, TableState)], excluding saved: [SavedRoutine] = [])
        -> [(source: T, table: T, key: String)] {
        let sources = tables.compactMap { item -> (T, TableState, String)? in
            guard !item.1.rows.isEmpty, !item.1.rows.contains(where: { $0.contains("") }),
                  let key = key(of: item.1) else { return nil }
            return (item.0, item.1, key)
        }
        var demonstrated: [(T, T, String)] = []
        var possible: [(T, T, String)] = []
        for (destination, target) in tables {
            for (reader, source, key) in sources where source.table != target.table {
                guard !saved.contains(where: { $0.sourceTable == source.table && $0.table == target.table }) else { continue }
                if TableBatch.canLearn(source: source, target: target, key: key) {
                    demonstrated.append((reader, destination, key))
                } else if target.rows.contains(where: { $0.contains("") }) {
                    possible.append((reader, destination, key))
                }
            }
        }
        // Never guess a direction from table order, row count, or a name like "Log".
        if !demonstrated.isEmpty { return demonstrated.count == 1 ? demonstrated : [] }
        return possible.count == 1 ? possible : []
    }

    /// The leftmost column whose values are all filled and unique (ignoring case): the IDs.
    static func key(of state: TableState) -> String? {
        state.headers.indices.first { column in
            let values = state.rows.map { $0[column] }
            let clean = values.allSatisfy { value in
                guard let first = value.first, let last = value.last else { return false }
                return !"=+-@".contains(first) && !first.isWhitespace && !last.isWhitespace
            }
            return clean && Set(values.map { $0.lowercased() }).count == values.count
        }.map { state.headers[$0] }
    }

    private static let locateScript = #"""
    function run() {
        const app = Application('com.apple.Numbers')
        if (!app.running() || !app.frontmost() || app.documents.length === 0) return ''
        const doc = app.documents[0]
        const file = doc.file()
        if (!file) return ''
        const sheet = doc.activeSheet()
        return JSON.stringify({path: file.toString(), sheet: sheet.name(), tables: sheet.tables.name()})
    }
    """#

    private static let problem = Problem()

    /// osascript with a static script, nothing on the command line from a document. The first call
    /// may wait for the person to answer macOS's "Etc. wants to control Numbers".
    private static func run(script: String) -> Data? {
        let process = Process()
        let output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", NumbersApp.script(script)]
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { return nil }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
        defer { timeout.cancel() }
        let data = try? output.fileHandleForReading.readToEnd()
        let message = (try? errors.fileHandleForReading.readToEnd()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            // -1743: macOS refused Apple Events to Numbers (Privacy & Security › Automation).
            problem.report(message.contains("-1743") ? "not allowed to control Numbers (error -1743)"
                                                     : "could not read Numbers (status \(process.terminationStatus))")
            return nil
        }
        problem.report(nil)
        return (data ?? Data()).filter { $0 != 0x0A }
    }

    /// Logs a problem once, and once again when it is gone.
    private final class Problem: @unchecked Sendable {
        private let lock = NSLock()
        private var last: String?

        func report(_ text: String?) {
            lock.lock()
            defer { lock.unlock() }
            guard text != last else { return }
            last = text
            Log.write("tables: " + (text ?? "Numbers readable"))
        }
    }
}

// MARK: --demo-table

/// `--demo-table`: PipCore's real engine on two made-up tables in memory, without Numbers. A moment
/// after start the made-up person types one example row; from there everything is the engine's:
/// the review, the writes, the read-backs, Stop and Undo. Words after `=`, comma-separated:
///     unverified  the second row reads back wrong, so the engine stops there ("couldn't verify")
///     yes         the made-up person approves 3 s after the review appears (otherwise: ⌃⏎ or a click)
///     stop        ... and presses Stop once the first row is verified
///     undo        ... and presses Undo 2 s after the result
///     invoices    the invoice tables of the sample workbook instead of the workshop
///     rule        (with invoices) ... and first says "Leave invoices over €1,000 to me"
enum MemoryTableDemo {
    static func words(_ arguments: [String]) -> Set<String>? {
        guard let flag = arguments.first(where: { $0 == "--demo-table" || $0.hasPrefix("--demo-table=") }) else { return nil }
        return Set(flag.drop(while: { $0 != "=" }).dropFirst().split(separator: ",").map(String.init))
    }

    static func make(arguments: [String]) -> TableSource? {
        guard let words = words(arguments) else { return nil }
        let unverified = words.contains("unverified")
        if words.contains("invoices") { return invoices(unverified: unverified) }
        let path = "/Demo/Workshop.numbers"
        let jobs = MemoryTable(TableState(documentID: path, sheet: "Workshop", table: "Jobs",
                                          headers: ["Ticket", "Studio", "Lead"],
                                          rows: [["K19", "Birch", "Ira"], ["J24", "Reed", "Asha"],
                                                 ["N36", "Cedar", "Kim"], ["V58", "Aster", "Mika"]]))
        let desk = MemoryTable(TableState(documentID: path, sheet: "Workshop", table: "Desk",
                                          headers: ["Reference", "First", "Second"],
                                          rows: Array(repeating: ["", "", ""], count: 4)),
                               badRow: unverified ? 4 : nil)
        let place = TablePlace(path: path, sheet: "Workshop", tables: ["Jobs", "Desk"])
        // The made-up person types K19 with the two names swapped, a few seconds after the baseline.
        Task {
            try? await Task.sleep(for: .seconds(3))
            desk.type(row: 0, ["K19", "Ira", "Birch"])
        }
        return TableSource(isActive: { true }, locate: { place },
                           pairs: { _ in NumbersSource.choose([(jobs, jobs.snapshot), (desk, desk.snapshot)])
                               .map { TablePair(source: $0.source, table: $0.table, key: $0.key) } })
    }
}

extension MemoryTableDemo {
    static let spokenRule = "Leave invoices over €1,000 to me"

    private static func invoices(unverified: Bool) -> TableSource {
        let path = "/Demo/Payables.numbers"
        let headers = ["Invoice", "Vendor", "Amount"]
        let inbox = MemoryTable(TableState(documentID: path, sheet: "Payables", table: "Invoices", headers: headers,
                                           rows: [["INV-204", "Alder Studio", "€1,840.00"], ["INV-205", "Fern Press", "€620.00"],
                                                  ["INV-206", "Ochre Paper", "€2,315.50"], ["INV-207", "Studio Eight", "€948.00"]]))
        let log = MemoryTable(TableState(documentID: path, sheet: "Payables", table: "Invoice Log", headers: headers,
                                         rows: Array(repeating: ["", "", ""], count: 5)),
                              badRow: unverified ? 4 : nil)
        let place = TablePlace(path: path, sheet: "Payables", tables: ["Invoices", "Invoice Log"])
        Task {
            try? await Task.sleep(for: .seconds(3))
            log.type(row: 0, ["INV-204", "Alder Studio", "€1,840.00"])
        }
        return TableSource(isActive: { true }, locate: { place },
                           pairs: { _ in NumbersSource.choose([(inbox, inbox.snapshot), (log, log.snapshot)])
                               .map { TablePair(source: $0.source, table: $0.table, key: $0.key) } })
    }
}

/// A table in memory with the adapter's rules: the whole snapshot must match before a row is replaced.
final class MemoryTable: TableWriter, @unchecked Sendable {
    private let lock = NSLock()
    private var state: TableState
    /// The physical row that reads back wrong (`--demo-table=unverified`).
    private let badRow: Int?

    init(_ state: TableState, badRow: Int? = nil) {
        self.state = state
        self.badRow = badRow
    }

    // The demo only writes these reversible, fictional rows in memory.
    var allowsVoiceApproval: Bool { true }
    var snapshot: TableState { lock.withLock { state } }

    func read() throws -> TableState { snapshot }

    /// The made-up person's own typing.
    func type(row: Int, _ values: [String]) {
        lock.withLock { state.rows[row] = values }
    }

    func replace(row: Int, expected: TableState, with values: [String]) throws {
        Thread.sleep(forTimeInterval: 0.6)   // about as long as Numbers takes, so the ticks can be seen
        try lock.withLock {
            guard state == expected, state.rows.indices.contains(row - 2) else { throw CocoaError(.fileWriteUnknown) }
            state.rows[row - 2] = row == badRow ? values.reversed() : values
        }
    }
}
