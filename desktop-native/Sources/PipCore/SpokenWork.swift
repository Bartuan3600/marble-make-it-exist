import Foundation

/// What the person told Eti to do when nothing is offered: "log these", "log the invoices, but leave out Birch".
/// Plain rules, no model. It only says which known work is meant. The offer, the one yes and every check
/// stay the same as for work Eti noticed by itself.
public struct SpokenWork: Equatable, Sendable {
    public enum What: Equatable, Sendable {
        /// "Log these": the document that is open decides.
        case onScreen
        /// The work was named. More than one: "statements" can be two kinds, the open document decides.
        case named([KnownProcess])
        /// Not work Eti knows, or not a request to start it.
        case unknown
        /// "Never mind."
        case nothing
    }
    public let what: What
    /// A change to make to the offer before the person sees it: "leave out Meridian", "only Nordlicht".
    public let change: String?
    /// Words left over that may name a row, such as "nordlicht" in "log the Nordlicht statement".
    public let names: [String]
    /// "The Nordlicht statement": one is meant, not all of them.
    private let isOne: Bool

    public static let longest = 280

    public init(_ text: String, in library: [KnownProcess] = ProcessLibrary.all) {
        var line = text.replacingOccurrences(of: "[’']", with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .!,"))
        // "Only log Nordlicht" means "log only Nordlicht".
        line = line.replacingOccurrences(of: #"(?i)^(?:please )?only (log|enter|record|register) "#, with: "$1 only ",
                                         options: .regularExpression)
        let parts = Self.split(line)
        isOne = parts.head.range(of: #"(?i)\bthe .*\b(?:statement|invoice)$"#, options: .regularExpression) != nil
        let words = KnownProcess.Field.plain(parts.head).split(separator: " ").map(String.init)

        guard text.count <= Self.longest, !words.isEmpty, !line.hasSuffix("?") || Self.asks.contains(words[0]) else {
            (what, change, names) = (.unknown, nil, [])
            return
        }
        if Self.dismissals.contains(words.joined(separator: " ")), parts.change == nil {
            (what, change, names) = (.nothing, nil, [])
            return
        }
        let noun = Self.noun(in: words, library: library)
        let rest = words.indices.filter { !(noun?.range.contains($0) ?? false) }.map { words[$0] }
        let starts = rest.contains(where: Self.verbs.contains)
        let others = rest.filter { !Self.verbs.contains($0) && !Self.fillers.contains($0) }
        guard !rest.contains(where: Self.otherWork.contains) else {
            (what, change, names) = (.unknown, nil, [])
            return
        }
        if let noun, starts || others.isEmpty {
            what = .named(noun.processes)
        } else if noun == nil, starts {
            what = .onScreen
        } else {
            (what, change, names) = (.unknown, nil, [])
            return
        }
        change = parts.change
        names = parts.change == nil ? others : []
    }

    /// The change for these rows. A left-over word counts only when a row really has it.
    /// nil with `names` not empty: the words name nothing that is there.
    public func change(for rows: [[String]]) -> String? {
        if let change { return change }
        let hits = names.filter { name in rows.contains { RowName(name)?.isIn($0) == true } }
        // One that is not there: the offer then asks which one, instead of taking all of them.
        guard !hits.isEmpty else { return isOne && !names.isEmpty ? "only " + names.joined(separator: " ") : nil }
        // "log the November statements" names every row: nothing to leave out.
        let wanted = rows.filter { row in hits.contains { RowName($0)?.isIn(row) == true } }
        let cells = rows.joined().flatMap { $0.split(separator: " ").map(String.init) }
        let spelled = hits.map { hit in cells.first { KnownProcess.Field.plain($0) == hit } ?? hit }
        return wanted.count == rows.count ? nil : "only " + spelled.joined(separator: " and ")
    }

    /// "Log Zurich" while only other names are there: it is not this work.
    public func fits(_ rows: [[String]]) -> Bool {
        guard what == .onScreen, !names.isEmpty else { return true }
        return names.contains { name in rows.contains { RowName(name)?.isIn($0) == true } }
    }

    // MARK: The words

    private static let verbs: Set<String> = [
        "log", "enter", "fill", "record", "register", "process", "handle", "finish", "complete", "do", "take", "continue",
        "carry", "add", "put", "start", "resume",
    ]
    private static let asks: Set<String> = ["can", "could", "would", "will", "please"]
    private static let fillers: Set<String> = [
        "hey", "hi", "ok", "okay", "eti", "please", "can", "could", "would", "will", "you", "now", "just", "go", "ahead", "and",
        "the", "a", "an", "this", "that", "these", "those", "it", "them", "all", "of", "my", "our", "me", "for", "to", "in",
        "into", "on", "up", "over", "with", "from", "here", "again", "rest", "others", "other", "ones", "one", "every", "each",
        "new", "open", "file", "files", "pdf", "pdfs", "document", "documents", "paper", "papers", "folder", "table", "sheet",
        "list", "log", "numbers", "row", "rows", "work", "task", "job", "everything", "same", "thing", "lets", "i", "want",
        "need", "have", "us", "is", "are", "what", "started",
    ]
    /// Words that ask for something else. Eti would rather say no than start the wrong work.
    private static let otherWork: Set<String> = [
        "dont", "not", "never", "stop", "cancel", "delete", "remove", "pay", "send", "email", "forward", "print", "share",
        "call", "book", "buy", "order", "translate", "write", "how", "why", "when", "who", "where", "undo",
    ]
    private static let dismissals: Set<String> = ["never mind", "nevermind", "cancel", "stop", "nothing", "forget it", "no"]

    /// "log these, but leave out Meridian" → "log these" and "leave out Meridian".
    private static func split(_ line: String) -> (head: String, change: String?) {
        let cut = #"(?i)(?:^|[ ,]+)(?:but|except(?: for)?|without|(?:and )?(?:leave out|skip)|leave(?= .+ out$)|only)(?: |$)"#
        guard let found = line.range(of: cut, options: .regularExpression) else { return (line, nil) }
        var tail = String(line[found.lowerBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        for (pattern, word) in [(#"(?i)^but "#, ""), (#"(?i)^and "#, ""), (#"(?i)^(?:except for|except|without|not) "#, "leave out "),
                                (#"(?i)^leave (.+) out$"#, "leave out $1"), (#"(?i) please$"#, "")] {
            tail = tail.replacingOccurrences(of: pattern, with: word, options: .regularExpression)
        }
        tail = tail.trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
        return (String(line[..<found.lowerBound]), tail.isEmpty ? nil : tail)
    }

    /// The longest name of a known work in the words. The same words can mean two kinds.
    private static func noun(in words: [String], library: [KnownProcess]) -> (processes: [KnownProcess], range: Range<Int>)? {
        var best: (processes: [KnownProcess], range: Range<Int>)?
        for process in library {
            let last = [process.item, process.items].compactMap { $0.split(separator: " ").last.map(String.init) }
            for phrase in [process.item, process.items] + last + process.documentPhrases + process.tableWords {
                let wanted = KnownProcess.Field.plain(phrase).split(separator: " ").map(String.init)
                guard !wanted.isEmpty, wanted.count <= words.count,
                      let at = (0...(words.count - wanted.count)).first(where: { words[$0...].starts(with: wanted) }) else { continue }
                let range = at..<at + wanted.count
                if best == nil || range.count > best!.range.count {
                    best = ([process], range)
                } else if range == best!.range, !best!.processes.contains(process) {
                    best!.processes.append(process)
                }
            }
        }
        return best
    }
}

/// A spoken name against the cells of a row. Speech may write "Alpen Rose" for "Alpenrose".
struct RowName {
    private let joined: String

    private init(joined: String) { self.joined = joined }

    /// Misheard by a letter or two: "Alpine Rose" for "Alpenrose". nil: nothing close, or two words are.
    func nearest(in rows: [[String]]) -> RowName? {
        let words = Set(rows.joined().flatMap { KnownProcess.Field.plain($0).split(separator: " ").map(String.init) })
        let close = words.filter { word in
            word.count >= 6 && word.contains(where: \.isLetter) && word.first == joined.first
                && Self.distance(word, joined) <= max(1, word.count / 4)
        }
        return close.count == 1 ? close.first.map(RowName.init(joined:)) : nil
    }

    /// Letters to add, drop or change.
    private static func distance(_ a: String, _ b: String) -> Int {
        let b = Array(b)
        var last = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var row = [i + 1]
            for (j, y) in b.enumerated() { row.append(min(last[j] + (x == y ? 0 : 1), last[j + 1] + 1, row[j] + 1)) }
            last = row
        }
        return last[b.count]
    }

    /// nil: too short, or only digits that could be part of a date or an amount.
    init?(_ text: String) {
        let words = KnownProcess.Field.plain(text).split(separator: " ")
        joined = words.joined()
        guard joined.count >= 3, joined.contains(where: \.isLetter) else { return nil }
    }

    func isIn(_ row: [String]) -> Bool {
        row.contains { cell in
            let words = KnownProcess.Field.plain(cell).split(separator: " ").map(String.init)
            return words.indices.contains { start in
                var run = ""
                for word in words[start...] {
                    run += word
                    if run == joined { return true }
                    if run.count >= joined.count { return false }
                }
                return false
            }
        }
    }
}

extension TablePreview {
    /// "Leave out Meridian", "only Nordlicht and Alpenrose". Every name must be on a row, or nothing changes.
    func named(_ text: String) -> TablePreview? {
        let line = text.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        guard let start = line.range(of: #"(?i)^(?:leave out|skip|without|only) (?:the )?"#, options: .regularExpression) else { return nil }
        let only = line.lowercased().hasPrefix("only")
        let names = line[start.upperBound...]
            .replacingOccurrences(of: #"(?i) (?:and|or) (?:the )?|, ?"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?i) (?:one|ones|row|rows|statements?|invoices?)(?=\n|$)"#, with: "", options: .regularExpression)
            .split(separator: "\n").map(String.init)
        let all = rows.map(\.values)
        let wanted = names.compactMap { name -> RowName? in
            guard let heard = RowName(name) else { return nil }
            return all.contains(where: heard.isIn) ? heard : heard.nearest(in: all)
        }
        guard !wanted.isEmpty, wanted.count == names.count else { return nil }
        let keep = rows.filter { row in wanted.contains { $0.isIn(row.values) } == only }
        guard !keep.isEmpty, keep.count < rows.count else { return nil }
        var result = self
        result.rows = zip(keep, rows).map { row, place in
            Row(caseID: row.caseID, label: row.label, range: place.range, values: row.values)
        }
        return result
    }
}

public extension ProcessMatcher {
    /// The document the person means: the newest one, or the newest of the kind they named.
    static func recognise(_ signals: [ActivitySignal], for told: SpokenWork, now: Date,
                          in library: [KnownProcess] = ProcessLibrary.all) -> Recognition {
        func isDocument(_ signal: ActivitySignal) -> Bool { if case .document = signal.what { true } else { false } }
        switch told.what {
        case .unknown, .nothing:
            return .nothing
        case .onScreen:
            return recognise(signals, now: now, in: library)
        case .named(let wanted):
            for document in signals.filter(isDocument).sorted(by: { $0.at > $1.at }) {
                let alone = signals.filter { !isDocument($0) } + [document]
                switch recognise(alone, now: now, in: library) {
                case .known(let match) where wanted.contains(match.process):
                    return .known(match)
                case .unsure(let all):
                    let named = all.filter(wanted.contains)
                    if named.count == 1 { return recognise(alone, now: now, in: named) }
                    if named.count > 1 { return .unsure(named) }
                default:
                    continue
                }
            }
            return .nothing
        }
    }
}
