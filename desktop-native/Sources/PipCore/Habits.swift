import CryptoKit
import Foundation

// Work the person does again and again: a kind of document whose values they type into a table.
// Eti compares a finished row with the documents that were open and keeps where each value came from,
// never the value. Plain rules and no model. A habit never writes anything: it only lets the known-work
// path (`TableBatch` with a mapping) make its offer, with the same plan, the same yes and the same checks.

/// One kind of work learned from rows the person filled in by hand.
public struct Habit: Codable, Equatable, Identifiable, Sendable {
    /// Where a value can come from: the label in front of it, and how to read it.
    struct Field: Codable, Equatable, Sendable {
        let header: String
        var labels: [String]
        let kind: LabelledText.Kind
        let isKey: Bool
    }

    /// A row that is not understood for certain yet. Labels and titles are scrambled (`HabitBook.scramble`).
    struct Example: Codable, Equatable, Sendable {
        let document: String
        let titles: [String]
        /// For every column: "kind:scrambled label".
        let columns: [[String]]
        /// For every column that could be the number of the document: its scrambled value. Two documents, two numbers.
        let keys: [String?]
    }

    public let id: String
    public let headers: [String]
    /// The table as it was named when the person last filled it by hand.
    public internal(set) var table: String
    /// "Delivery note". nil: seen once, not understood yet.
    public internal(set) var title: String?
    var fields: [Field] = []
    var examples: [Example] = []
    /// The documents the person did by hand, scrambled.
    var documents: [String] = []
    /// Days this work was done, by hand or by Eti after a yes: "2026-12-11".
    public internal(set) var days: [String] = []
    public internal(set) var lastAt: Date
    var approvals = 0
    var refusals = 0
    /// Two times no in a row: nothing is offered until then.
    public internal(set) var quietUntil: Date?
    /// The person took the last run back.
    var undone = false
    public var isOn = true

    public var isReady: Bool { title != nil }
    public var byHand: Int { documents.count }

    /// Offered as soon as its document and its table are open. Before that only after a row typed by hand.
    public var isUsual: Bool { isReady && !undone && (approvals > 0 || (byHand >= 3 && days.count >= 2)) }

    /// 1 = Sunday. nil: fewer than four days, or no clear favourite. It is said, it never triggers anything.
    public var weekday: Int? {
        let all = days.compactMap(Self.weekday)
        guard all.count >= 4, let best = Dictionary(grouping: all, by: { $0 }).max(by: { $0.value.count < $1.value.count }),
              best.value.count * 4 >= all.count * 3 else { return nil }
        return best.key
    }

    private static func weekday(_ day: String) -> Int? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard p.count == 3, let date = calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return nil }
        return calendar.component(.weekday, from: date)
    }

    /// "You did 2 of these yourself", "You did this on 5 days, mostly on Fridays"
    public var reason: String {
        guard days.count >= 3 else { return "You did \(byHand) of these yourself" }
        let names = ["Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays"]
        return "You did this on \(days.count) days" + (weekday.map { ", mostly on \(names[$0 - 1])" } ?? "")
    }

    /// As the matcher and the document reader use it. nil: not understood yet.
    public var process: KnownProcess? {
        guard let title else { return nil }
        let sample = ProcessLibrary.all.first { $0.documentPhrases.map(KnownProcess.Field.plain).contains(KnownProcess.Field.plain(title)) }
        let item = sample?.item ?? title.lowercased()
        let items = sample?.items ?? Self.plural(item)
        return KnownProcess(
            id: KnownProcess.learned + id, name: "Log \(items)", item: item, items: items, documentPhrases: [title], tableWords: [],
            fields: fields.map { field in
                var out = KnownProcess.Field(field.labels[0], aliases: Array(field.labels.dropFirst()), isKey: field.isKey)
                out.kind = field.kind
                out.header = field.header
                return out
            },
            steps: [.init(.eti, .readDocuments, "Read the \(items)"), .init(.eti, .fillTable, "Fill \(table)"),
                    .init(.you, .person, "Check the rows")],
            canFinish: true)
    }

    private static func plural(_ item: String) -> String {
        if item.hasSuffix("s") { return item }
        return item.hasSuffix("y") && !["ay", "ey", "oy"].contains(where: item.hasSuffix) ? item.dropLast() + "ies" : item + "s"
    }
}

/// What the person's rows taught, in one private file. No cell value, file name or document text is kept.
public final class HabitBook: @unchecked Sendable {
    public enum Lesson: Equatable, Sendable {
        case nothing
        /// Understood once. One more, and Eti offers the rest.
        case first
        /// Just learned, or done by hand again.
        case ready(Habit)
    }
    public enum Answer: Sendable { case yes, no, undo }

    public static let keeps = 40
    static let quietDays = 14

    private struct Saved: Codable {
        var salt: Data
        var isOn = true
        var habits: [Habit] = []
    }

    private let lock = NSLock()
    private let file: PrivateFile<Saved>
    private var saved: Saved
    /// The person did one by hand since the app started, so the rest of it is welcome.
    private var warm = Set<String>()

    /// `url == nil` keeps everything in memory (tests, demos).
    public init(url: URL?) {
        file = PrivateFile(url: url)
        saved = file.load() ?? Saved(salt: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    /// Understood work, the newest first.
    public var all: [Habit] { lock.withLock { saved.habits.filter(\.isReady) } }

    public var isOn: Bool { lock.withLock { saved.isOn } }

    // MARK: Learn

    /// The one row the person finished between two looks. nil: none, several at once, or another table.
    public static func finished(_ old: TableState, _ new: TableState) -> Int? {
        guard old.documentID == new.documentID, old.sheet == new.sheet, old.table == new.table, old.headers == new.headers,
              new.rows.count >= old.rows.count else { return nil }
        var changed: [Int] = []
        for index in new.rows.indices {
            let same = old.rows.indices.contains(index) ? new.sameRow(index, as: old) : new.rows[index].allSatisfy(\.isEmpty)
            if !same { changed.append(index) }
        }
        guard changed.count == 1, new.rows[changed[0]].allSatisfy({ !blankField($0) }) else { return nil }
        return changed[0]
    }

    /// The person filled in `row` while these documents were open. Exactly one of them must explain every cell.
    public func learn(row: Int, of table: TableState, from documents: [(file: URL, text: String)], at now: Date = Date()) -> Lesson {
        guard isOn, table.rows.indices.contains(row), (2...12).contains(table.headers.count),
              Set(table.headers.map(KnownProcess.Field.plain)).count == table.headers.count else { return .nothing }
        let seen = documents.compactMap { document -> (Reading, URL)? in
            Reading(document.text, row: table.rows[row], numbers: table.numbers?[row]).map { ($0, document.file) }
        }
        guard seen.count == 1, let (reading, document) = seen.first else { return .nothing }
        // What Eti can finish already needs no lesson.
        if case .known(let match) = Self.recognise(reading.text, table, in: ProcessLibrary.all), match.process.canFinish,
           match.columns != nil { return .nothing }

        return lock.withLock {
            var next = saved
            let salt = saved.salt
            let lesson = Self.learn(reading, document, table, now, &next, scramble: { Self.scramble($0, salt) })
            guard next.habits != saved.habits else { return lesson }
            guard (try? file.save(next)) != nil else { return .nothing }
            saved = next
            if case .ready(let habit) = lesson { warm.insert(habit.id) }
            return lesson
        }
    }

    private static func learn(_ reading: Reading, _ document: URL, _ table: TableState, _ now: Date, _ saved: inout Saved,
                              scramble: (String) -> String) -> Lesson {
        let mark = scramble(reading.text), day = day(now)
        func put(_ habit: Habit, replacing old: String?) {
            saved.habits.removeAll { $0.id == old || $0.id == habit.id }
            saved.habits.insert(habit, at: 0)
            // What was never understood goes first, then the oldest.
            while saved.habits.count > keeps {
                saved.habits.remove(at: saved.habits.lastIndex { !$0.isReady } ?? saved.habits.count - 1)
            }
        }

        // Known work, done by hand once more. Another sender may use another label for the same column.
        for var habit in saved.habits where habit.isReady && habit.headers == table.headers {
            guard let title = habit.title, reading.titles.contains(where: { same($0, title) }) else { continue }
            guard !habit.documents.contains(mark) else { return .ready(habit) }
            guard let fields = extend(habit.fields, with: reading) else { continue }
            habit.fields = fields
            guard let process = habit.process, reading.proves(process, table) else { continue }
            habit.table = table.table
            habit.note(document: mark, day: day, at: now)
            put(habit, replacing: nil)
            return .ready(habit)
        }

        // Seen before, not understood for certain yet: only what both rows have in common can be true.
        for var habit in saved.habits where !habit.isReady && habit.headers == table.headers {
            guard !habit.examples.contains(where: { $0.document == mark }) else { return .nothing }
            let common = reading.keeping(
                titles: { title in habit.examples.allSatisfy { $0.titles.contains(scramble(KnownProcess.Field.plain(title))) } },
                options: { column, option in habit.examples.allSatisfy { $0.columns[column].contains(stamp(option, scramble)) } })
            guard !common.titles.isEmpty, common.columns.allSatisfy({ !$0.isEmpty }) else { continue }
            let example = example(reading, mark, scramble)
            let examples = habit.examples + [example]
            let isNumber = { (column: Int) -> Bool in
                let values = examples.map { $0.keys[column] }
                return !values.contains(nil) && Set(values).count == values.count
            }
            habit.examples = Array(examples.suffix(6))
            habit.table = table.table
            habit.note(document: mark, day: day, at: now)
            if let (title, fields) = resolve(common, table, document, isNumber: isNumber) {
                habit.title = title
                habit.fields = fields
                habit.examples = []      // understood: the single rows are not needed any more
                let older = saved.habits.first { $0.isReady && $0.headers == habit.headers && same($0.title ?? "", title) }
                put(habit, replacing: older?.id)
                return .ready(habit)
            }
            put(habit, replacing: nil)
            return .nothing
        }

        var habit = Habit(id: UUID().uuidString, headers: table.headers, table: table.table, lastAt: now)
        habit.examples = [example(reading, mark, scramble)]
        habit.note(document: mark, day: day, at: now)
        put(habit, replacing: nil)
        return resolve(reading, table, document, isNumber: { _ in true }) == nil ? .nothing : .first
    }

    private static func example(_ reading: Reading, _ mark: String, _ scramble: (String) -> String) -> Habit.Example {
        Habit.Example(document: mark, titles: reading.titles.map { scramble(KnownProcess.Field.plain($0)) },
                      columns: reading.columns.map { $0.map { stamp($0, scramble) } },
                      keys: zip(reading.columns, reading.row).map { options, value in
                          options.contains { $0.kind == .key } ? scramble(KnownProcess.Field.plain(value)) : nil
                      })
    }

    private static func stamp(_ option: Reading.Option, _ scramble: (String) -> String) -> String {
        option.kind.rawValue + ":" + scramble(KnownProcess.Field.plain(option.label))
    }

    /// One label for one column, a number that tells documents apart, and a title. Then the whole document must
    /// read back as exactly the row the person typed, by the same code that would fill the table later.
    private static func resolve(_ reading: Reading, _ table: TableState, _ document: URL,
                                isNumber: (Int) -> Bool) -> (String, [Habit.Field])? {
        guard let columns = reading.separated(headers: table.headers),
              let key = columns.indices.first(where: { c in isNumber(c) && columns[c].contains { $0.kind == .key } }) else { return nil }
        var fields: [Habit.Field] = []
        for (index, options) in columns.enumerated() {
            let order: [LabelledText.Kind] = index == key ? [.key] : [.amount, .day, .month, .name, .key, .text]
            guard let kind = order.first(where: { kind in options.contains { $0.kind == kind } }) else { return nil }
            fields.append(.init(header: table.headers[index], labels: options.filter { $0.kind == kind }.map(\.label),
                                kind: kind, isKey: index == key))
        }
        for title in reading.titles.enumerated().sorted(by: {
            let a = score($0.element, fields[key], table, document), b = score($1.element, fields[key], table, document)
            return a == b ? $0.offset < $1.offset : a > b
        }).map(\.element) {
            var trial = Habit(id: "trial", headers: table.headers, table: table.table, lastAt: Date())
            trial.title = title
            trial.fields = fields
            if let process = trial.process, reading.proves(process, table) { return (title, fields) }
        }
        return nil
    }

    /// A letterhead stands above the title and is the same on every paper of that sender. The title is the
    /// line that also names the number, the table or the file.
    private static func score(_ title: String, _ key: Habit.Field, _ table: TableState, _ document: URL) -> Int {
        let plain = KnownProcess.Field.plain(title)
        func stems(_ text: String) -> Set<String> {
            Set(KnownProcess.Field.plain(text).split(separator: " ").filter { $0.count > 3 }.map { String($0.prefix(5)) })
        }
        let words = stems(title)
        var score = 0
        if ProcessLibrary.all.contains(where: { $0.documentPhrases.contains { KnownProcess.Field.plain($0) == plain } }) { score += 4 }
        for hint in [key.labels.joined(separator: " "), table.table, document.deletingPathExtension().lastPathComponent]
        where !words.isDisjoint(with: stems(hint)) { score += 1 }
        let last = plain.split(separator: " ").last.map(String.init) ?? ""
        if ["gmbh", "ag", "kg", "ltd", "inc", "llc", "se", "bv", "co", "plc", "ug", "sarl"].contains(last) { score -= 4 }
        return score
    }

    /// nil: this document does not fit the columns. A column with one clear new label learns it.
    private static func extend(_ fields: [Habit.Field], with reading: Reading) -> [Habit.Field]? {
        guard fields.count == reading.columns.count else { return nil }
        var out = fields
        for (index, options) in reading.columns.enumerated() {
            let fitting = options.filter { $0.kind == fields[index].kind }
            if fitting.contains(where: { option in fields[index].labels.contains { same($0, option.label) } }) { continue }
            let others = fields.enumerated().filter { $0.offset != index }.flatMap(\.element.labels)
            let new = fitting.filter { option in !others.contains { same($0, option.label) } }
            guard new.count == 1, out[index].labels.count < 12 else { return nil }
            out[index].labels.append(new[0].label)
        }
        return out
    }

    // MARK: Recognise

    /// Learned work for the open document. With `table`: only what may be offered now for exactly these columns.
    /// Without: is this paper known at all, also when it is switched off. nil: none, or more than one kind fits.
    public func recognise(_ signals: [ActivitySignal], table headers: [String]?, now: Date = Date()) -> (match: ProcessMatch, habit: Habit)? {
        let habits = lock.withLock { saved.isOn ? saved.habits : [] }
        let warm = lock.withLock { self.warm }
        guard habits.contains(where: \.isReady), let text = Self.newestText(signals) else { return nil }
        let words = " " + KnownProcess.Field.plain(text) + " "      // once, before the full look at each candidate
        let fitting = habits.filter { (habit: Habit) -> Bool in
            guard let title = habit.title, words.contains(" " + KnownProcess.Field.plain(title) + " ") else { return false }
            guard let headers else { return true }
            guard habit.isOn else { return false }
            if let quiet = habit.quietUntil, quiet > now { return false }
            return habit.headers == headers && (habit.isUsual || warm.contains(habit.id))
        }
        let found = fitting.compactMap { habit -> (match: ProcessMatch, habit: Habit)? in
            guard let process = habit.process,
                  case .known(let seen) = ProcessMatcher.recognise(signals, now: now, in: ProcessLibrary.around(process)),
                  seen.process.id == process.id, headers == nil || seen.columns != nil else { return nil }
            return (ProcessMatch(process: process, reasons: [habit.reason] + seen.reasons, document: seen.document,
                                 columns: seen.columns), habit)
        }
        return found.count == 1 ? found[0] : nil
    }

    private static func newestText(_ signals: [ActivitySignal]) -> String? {
        var newest: (at: Date, text: String)?
        for signal in signals {
            if case .document(_, let text) = signal.what, newest.map({ signal.at >= $0.at }) ?? true { newest = (signal.at, text) }
        }
        return newest?.text
    }

    /// What the open document is, with everything the person taught. `told`: they asked for it, so it does not
    /// have to be usual. The samples Eti can finish come first, so nothing learned changes how they work.
    public func look(_ signals: [ActivitySignal], tables: [[String]], told: SpokenWork? = nil, now: Date = Date()) -> Recognition {
        let paper = recognise(signals, table: nil, now: now)
        if let told {
            return ProcessMatcher.recognise(signals, for: told, now: now, in: library(with: paper?.match.process))
        }
        let seen = ProcessMatcher.recognise(signals, now: now)
        if case .known(let match) = seen, match.process.canFinish, match.columns != nil { return seen }
        for headers in tables {
            if let found = recognise(signals, table: headers, now: now) { return .known(found.match) }
        }
        // Known from the person, only not the moment for an offer.
        return paper.map { .known(ProcessMatch(process: $0.match.process, reasons: $0.match.reasons, document: $0.match.document, columns: nil)) } ?? seen
    }

    /// What "log these" can mean while these things are open.
    public func library(for signals: [ActivitySignal], now: Date = Date()) -> [KnownProcess] {
        library(with: recognise(signals, table: nil, now: now)?.match.process)
    }

    private func library(with learned: KnownProcess?) -> [KnownProcess] { learned.map(ProcessLibrary.around) ?? ProcessLibrary.all }

    fileprivate static func recognise(_ text: String, _ table: TableState, in library: [KnownProcess]) -> Recognition {
        let now = Date()
        return ProcessMatcher.recognise([
            ActivitySignal(at: now, bundleID: "", what: .document(file: URL(fileURLWithPath: "/document.pdf"), text: text)),
            ActivitySignal(at: now, bundleID: "", what: .table(name: table.table, headers: table.headers)),
        ], now: now, in: library)
    }

    // MARK: Answers and the window

    /// What the person said to an offer for this work. `id` is the habit's, or the process's made from it.
    @discardableResult
    public func answer(_ answer: Answer, to id: String, at now: Date = Date()) -> Bool {
        let id = id.hasPrefix(KnownProcess.learned) ? String(id.dropFirst(KnownProcess.learned.count)) : id
        return change { saved in
            guard let index = saved.habits.firstIndex(where: { $0.id == id }) else { return }
            switch answer {
            case .yes:
                saved.habits[index].approvals += 1
                saved.habits[index].refusals = 0
                saved.habits[index].undone = false
                saved.habits[index].note(document: nil, day: Self.day(now), at: now)
            case .no:
                saved.habits[index].refusals += 1
                if saved.habits[index].refusals >= 2 {
                    saved.habits[index].refusals = 0
                    saved.habits[index].quietUntil = now.addingTimeInterval(Double(Self.quietDays) * 86_400)
                }
            case .undo:
                saved.habits[index].undone = true
                warm.remove(id)
            }
        }
    }

    /// Switching one on again also ends its quiet days.
    @discardableResult
    public func set(_ id: String, on: Bool) -> Bool {
        change { saved in
            guard let index = saved.habits.firstIndex(where: { $0.id == id }) else { return }
            saved.habits[index].isOn = on
            if on { saved.habits[index].quietUntil = nil }
        }
    }

    @discardableResult
    public func forget(_ id: String) -> Bool {
        change { $0.habits.removeAll { $0.id == id } }
    }

    /// Off: no row is looked at and nothing learned is offered. Rows that were not understood yet are deleted.
    @discardableResult
    public func learns(_ on: Bool) -> Bool {
        change { saved in
            saved.isOn = on
            if !on { saved.habits.removeAll { !$0.isReady } }
        }
    }

    /// false: the file could not be written; what was there then stays.
    private func change(_ edit: (inout Saved) -> Void) -> Bool {
        lock.withLock {
            var next = saved
            edit(&next)
            guard (try? file.save(next)) != nil else { return false }
            saved = next
            return true
        }
    }

    // MARK: Small things

    /// Keyed with a random number of this Mac, so the file does not say what stood in a document.
    /// It is no protection against someone who can read the file and guess.
    private static func scramble(_ text: String, _ salt: Data) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: salt)).prefix(12)).base64EncodedString()
    }

    private static func same(_ a: String, _ b: String) -> Bool { KnownProcess.Field.plain(a) == KnownProcess.Field.plain(b) }

    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }
}

private extension Habit {
    mutating func note(document: String?, day: String, at now: Date) {
        if let document, !documents.contains(document) { documents = (documents + [document]).suffix(60) }
        if !days.contains(day) { days = (days + [day]).suffix(60) }
        lastAt = now
    }
}

/// One document beside the row the person typed from it: every title it could have, and for every cell
/// each label that stands in front of exactly that value.
struct Reading {
    struct Option: Hashable {
        let label: String
        let kind: LabelledText.Kind
    }

    let text: String
    let row: [String]
    let numbers: [Double?]?
    private(set) var titles: [String]
    private(set) var columns: [[Option]]

    /// nil: a cell does not stand in the document behind a label, so the row is not from it, or not only.
    init?(_ text: String, row: [String], numbers: [Double?]?) {
        let text = text.precomposedStringWithCompatibilityMapping
        self.text = text
        self.row = row
        self.numbers = numbers
        let lines = text.split(whereSeparator: \.isNewline).prefix(400).map { LabelledText.words(String($0)) }.filter { !$0.isEmpty }
        var columns: [[Option]] = []
        for (index, value) in row.enumerated() {
            let found = Self.options(value, numbers?[index], in: lines)
            guard !found.isEmpty else { return nil }
            columns.append(found)
        }
        self.columns = columns
        titles = Self.titles(lines, without: row)
        guard !titles.isEmpty else { return nil }
        prune()
        guard self.columns.allSatisfy({ !$0.isEmpty }) else { return nil }
    }

    func keeping(titles keep: (String) -> Bool, options: (Int, Option) -> Bool) -> Reading {
        var out = self
        out.titles = titles.filter(keep)
        out.columns = columns.enumerated().map { index, all in all.filter { options(index, $0) } }
        return out
    }

    /// Two columns can show the same value, such as two dates. The one that is named like the label gets it.
    /// nil: a label could still belong to two columns. Another document will tell.
    func separated(headers: [String]) -> [[Option]]? {
        let plain = KnownProcess.Field.plain
        var out = columns
        for (index, header) in headers.enumerated() {
            let own = out[index].filter { plain($0.label) == plain(header) }
            guard !own.isEmpty else { continue }
            for other in out.indices where other != index { out[other].removeAll { plain($0.label) == plain(header) } }
        }
        let labels = out.map { Set($0.map { plain($0.label) }) }
        guard labels.allSatisfy({ !$0.isEmpty }), Set(labels.joined()).count == labels.map(\.count).reduce(0, +) else { return nil }
        return out
    }

    /// The document is recognised as this work and gives back exactly the row the person typed.
    func proves(_ process: KnownProcess, _ table: TableState) -> Bool {
        guard case .known(let match) = HabitBook.recognise(text, table, in: ProcessLibrary.around(process)),
              match.process.id == process.id, let order = match.columns?.map(\.source),
              case .success(let values) = ProcessDocuments.values(in: text, process) else { return false }
        let byName = Dictionary(uniqueKeysWithValues: zip(process.fields.map(\.name), values))
        return order.count == row.count && order.indices.allSatisfy { index in
            byName[order[index]].map { CellAmount.matchesExample($0, nil, row[index], numbers?[index]) } ?? false
        }
    }

    /// A label that stands in the document twice, with two values, names neither of them.
    private mutating func prune() {
        let all = columns
        for index in all.indices {
            columns[index] = all[index].filter { option in
                let process = Self.process(all.enumerated().map { $0 == index ? [option] : $1.filter {
                    KnownProcess.Field.plain($0.label) != KnownProcess.Field.plain(option.label) } })
                let found = LabelledText(process).read(text).filter { $0.field == "\(index)" }
                return !found.isEmpty && found.allSatisfy { one in
                    if case .text(let value) = one.value { Self.same(value, row[index], numbers?[index]) } else { false }
                }
            }
        }
    }

    private static func process(_ columns: [[Option]]) -> KnownProcess {
        var taken = Set<String>()
        return KnownProcess(id: "trial", name: "", item: "", items: "", documentPhrases: [], tableWords: [],
                            fields: columns.enumerated().compactMap { index, options in
                                let labels = options.map(\.label).filter { taken.insert(KnownProcess.Field.plain($0)).inserted }
                                guard let kind = options.first?.kind, !labels.isEmpty else { return nil }
                                var field = KnownProcess.Field("\(index)", aliases: labels)
                                field.kind = kind
                                return field
                            }, steps: [], canFinish: false)
    }

    private static func same(_ value: String, _ typed: String, _ number: Double?) -> Bool {
        CellAmount.matchesExample(value, nil, typed, number)
    }

    /// "Label: value", "Label value", or the label alone on the line above.
    private static func options(_ typed: String, _ number: Double?, in lines: [[String]]) -> [Option] {
        var out: [Option] = []
        func add(_ words: some Collection<String>, _ kinds: [LabelledText.Kind]) {
            let label = words.joined(separator: " ")
            guard (1...5).contains(words.count), label.count <= 40, !label.contains(where: \.isNumber),
                  KnownProcess.Field.plain(label).count > 1, label.first?.isLetter == true else { return }
            for kind in kinds where !out.contains(where: { $0.kind == kind && KnownProcess.Field.plain($0.label) == KnownProcess.Field.plain(label) }) {
                out.append(Option(label: label, kind: kind))
            }
        }
        for (index, words) in lines.enumerated() where words.count <= 60 {
            for start in words.indices {
                let colon = start > 1 && words[start - 1] == ":"
                let bare = !colon && (1...5).contains(start) && !words[..<start].contains(":")
                let below = start == 0 && index > 0 && lines[index - 1].count <= 6
                guard colon || bare || below else { continue }
                for end in start + 1...min(words.count, start + 10) {
                    guard end == words.count || (colon && words[end...].contains(":")) else { continue }
                    let kinds = kinds(Array(words[start..<end]), typed, number, sure: colon)
                    guard !kinds.isEmpty else { continue }
                    if colon {
                        let from = words[..<(start - 1)].lastIndex(of: ":").map { $0 + 1 } ?? 0
                        if from == 0 { add(words[..<(start - 1)], kinds) }
                        else { for count in 1...4 where start - 1 - count > from { add(words[(start - 1 - count)..<(start - 1)], kinds) } }
                    } else if bare {
                        add(words[..<start], kinds)
                    } else {
                        let above = lines[index - 1]
                        let label = above.last == ":" ? above.dropLast() : above[...]
                        if !label.contains(":") { add(label, kinds) }
                    }
                }
            }
        }
        return out
    }

    /// Every way to read these words that gives what the person typed.
    private static func kinds(_ words: [String], _ typed: String, _ number: Double?, sure: Bool) -> [LabelledText.Kind] {
        let text = words.joined(separator: " ")
        return LabelledText.Kind.allCases.filter { kind in
            // "88123" can be an order number. Only money or cents make it an amount.
            if kind == .amount, !WrittenValue.hasCurrency(text), !text.contains(where: { ".,".contains($0) }) { return false }
            if kind == .text || kind == .name, text != typed { return false }
            var field = KnownProcess.Field("value")
            field.kind = kind
            guard case .text(let value)? = LabelledText.value(words, for: field, sure: sure) else { return false }
            return same(value, typed, number)
        }
    }

    /// Short lines near the top that could say what kind of paper it is: "Delivery note DN-204" gives "Delivery note".
    private static func titles(_ lines: [[String]], without row: [String]) -> [String] {
        let typed = Set(row.map(KnownProcess.Field.plain))
        var out: [String] = []
        for words in lines.prefix(12) {
            var title = Array(words.prefix { !$0.contains(where: \.isNumber) && $0 != ":" })
            guard title.count == words.count || words[title.count] != ":" else { continue }   // a label
            while let last = title.last, ["no", "nr", "number", "nummer", ""].contains(KnownProcess.Field.plain(last)) { title.removeLast() }
            let text = title.joined(separator: " "), plain = KnownProcess.Field.plain(text)
            guard (1...5).contains(title.count), plain.count >= 4, text.first?.isUppercase == true, !typed.contains(plain),
                  text.last.map({ !".,!?;".contains($0) }) == true,
                  !out.contains(where: { KnownProcess.Field.plain($0) == plain }) else { continue }
            out.append(text)
        }
        return out
    }
}
