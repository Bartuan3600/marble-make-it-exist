import Foundation

/// Says which known process the last minute looks like. Plain rules, the same answer every time, no model.
///
/// The newest open document decides, alone. It must say what it is and look like it:
/// 1. A title near the top names the kind ("Commission statement"), and the key label ("Statement no.") plus
///    one more label of that process are there, or three labels without the key.
/// 2. Without a title, a phrase somewhere in the text needs the key label plus two more.
/// 3. The first title wins: a payment reminder that names an invoice stays a payment reminder. A title of
///    another kind (credit note, contract, newsletter) and a printed mail stay quiet.
/// If two processes are left, the open table or two more labels decide. Otherwise it is `.unsure`.
/// Window titles never count, and a table never counts without a document.
public struct ProcessMatcher {
    public static func recognise(_ signals: [ActivitySignal], now: Date, window: TimeInterval = 90,
                                 in library: [KnownProcess] = ProcessLibrary.all) -> Recognition {
        var document: (at: Date, file: URL, text: String)?
        var table: (at: Date, name: String, headers: [String])?
        for signal in signals where signal.at <= now && now.timeIntervalSince(signal.at) <= window {
            switch signal.what {
            case .window: break
            case let .document(file, text):
                if document.map({ signal.at >= $0.at }) ?? true { document = (signal.at, file, text) }
            case let .table(name, headers):
                if table.map({ signal.at >= $0.at }) ?? true { table = (signal.at, name, headers) }
            }
        }
        guard let document else { return .nothing }

        let found = DocumentReading(document.text, library: library).candidates()
        guard !found.isEmpty else { return .nothing }
        let candidates = found.map { candidate in
            let process = library[candidate.process]
            let columns = table.flatMap { process.columns(for: $0.headers) }
            let named = table.map { names($0.name, process) } ?? false
            return (process: process, labels: candidate.labels, columns: columns,
                    support: columns == nil ? 0 : (named ? 2 : 1))
        }
        guard let best = candidates.first(where: { one in
            candidates.allSatisfy { other in
                other.process.id == one.process.id || one.support > other.support
                    || (one.support == other.support && one.labels.count >= other.labels.count + 2)
            }
        }) else { return .unsure(candidates.map(\.process)) }

        var reasons = ["Open: \(document.file.lastPathComponent), \(article(best.process.item)) \(best.process.item)"]
        if let columns = best.columns, let table {
            let name = table.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let all = columns.count == best.process.fields.count
            reasons.append("\(name.isEmpty ? "The open table" : name) has "
                + (all ? "the same \(columns.count) columns"
                       : "\(columns.count) matching column\(columns.count == 1 ? "" : "s")"))
        } else {
            reasons.append("It has the labels \(list(best.labels))")   // two reasons are enough
        }
        return .known(ProcessMatch(process: best.process, reasons: reasons, document: document.file, columns: best.columns))
    }

    private static func names(_ table: String, _ process: KnownProcess) -> Bool {
        let words = Set(KnownProcess.Field.plain(table).split(separator: " "))
        return process.tableWords.contains { word in
            let wanted = KnownProcess.Field.plain(word).split(separator: " ")
            return !wanted.isEmpty && wanted.allSatisfy(words.contains)
        }
    }

    private static func article(_ noun: String) -> String {
        noun.first.map { "aeiou".contains($0) } ?? false ? "an" : "a"
    }

    private static func list(_ labels: [String]) -> String {
        let shown = labels.prefix(4)
        guard let last = shown.last, shown.count > 1 else { return shown.first ?? "" }
        return shown.dropLast().joined(separator: ", ") + " and " + last
    }
}

/// One document, read once: its titles and the field labels of every process.
private struct DocumentReading {
    struct Candidate {
        let process: Int
        /// As the document writes them, one per field.
        let labels: [String]
    }

    /// Papers Eti does not know, which often mention the ones it does. They name a kind too.
    private static let otherKinds = [
        "credit note", "quote", "quotation", "offer", "order confirmation", "contract", "agreement", "newsletter",
        "terms and conditions", "proforma invoice", "pro forma invoice", "minutes", "Gutschrift", "Angebot",
        "Auftragsbestätigung", "Vertrag", "Vereinbarung", "AGB", "Protokoll", "Proformarechnung",
    ]

    private struct Phrase {
        let words: [String]
        /// nil: a kind of paper Eti does not know.
        let process: Int?
    }
    private struct Label {
        let words: [String]
        let process: Int
        let field: Int
        let isKey: Bool
    }
    private struct Hit {
        let process: Int?
        let range: Range<Int>
    }
    private struct Found {
        var labels: [Int: String] = [:]
        var order: [Int] = []
        var hasKey = false
    }

    private let lines: [Line]
    private let phrases: [String: [Phrase]]
    private let labels: [String: [Label]]
    private let processes: Range<Int>

    init(_ text: String, library: [KnownProcess]) {
        lines = text.split(whereSeparator: \.isNewline).flatMap { Line.parts(of: $0) }
        processes = library.indices

        var phrases: [Phrase] = Self.otherKinds.map { Phrase(words: Self.words($0), process: nil) }
        var labels: [Label] = []
        for (index, process) in library.enumerated() {
            phrases += process.documentPhrases.map { Phrase(words: Self.words($0), process: index) }
            for (number, field) in process.fields.enumerated() {
                labels += ([field.name] + field.aliases).map {
                    Label(words: Self.words($0), process: index, field: number, isKey: field.isKey)
                }
            }
        }
        // The longest comes first, so "invoice reminder" is not read as "invoice".
        self.phrases = Dictionary(grouping: phrases.filter { !$0.words.isEmpty }) { $0.words[0] }
            .mapValues { $0.sorted { $0.words.count > $1.words.count } }
        self.labels = Dictionary(grouping: labels.filter { !$0.words.isEmpty }) { $0.words[0] }
            .mapValues { $0.sorted { $0.words.count > $1.words.count } }
    }

    private static func words(_ text: String) -> [String] {
        KnownProcess.Field.plain(text).split(separator: " ").map(String.init)
    }

    func candidates() -> [Candidate] {
        guard !isMail else { return [] }
        let title = firstTitle()
        if let title, title.processes.isEmpty { return [] }

        let found = readLabels(title: title?.line)
        let possible = title?.processes ?? mentioned()
        return possible.sorted().compactMap { process in
            guard let one = found[process] else { return nil }
            let enough = title == nil ? one.hasKey && one.order.count >= 3 : one.order.count >= (one.hasKey ? 2 : 3)
            return enough ? Candidate(process: process, labels: one.order.compactMap { one.labels[$0] }) : nil
        }
    }

    /// A printed or copied mail has a sender and a subject line. It is about the work, it is not the document.
    private var isMail: Bool {
        let starts = Set(lines.prefix(30).filter { $0.words.count > 1 && $0.hasColon(after: 0) }.map { $0.words[0].plain })
        return !starts.isDisjoint(with: ["from", "von"]) && !starts.isDisjoint(with: ["subject", "betreff"])
    }

    // MARK: Titles

    /// The first short line near the top that names a kind of paper. No processes: a kind Eti does not know.
    private func firstTitle() -> (line: Int, processes: Set<Int>)? {
        for (index, line) in lines.prefix(30).enumerated() {
            guard (1...8).contains(line.words.count), !line.endsASentence,
                  let first = hits(in: line.words.map(\.plain)).first,
                  line.startsLikeATitle(0) || (first.range.upperBound == line.words.count
                      && line.startsLikeATitle(first.range.lowerBound)) else { continue }   // "acme Commission statement": a logo
            // "Newsletter: commission statement" as the very first line does name the kind.
            let opensAsOther = index == 0 && first.process == nil && first.range.lowerBound == 0
            guard opensAsOther || !isLabel(first, of: line) else { continue }
            guard let process = first.process else { return (index, []) }
            // "Invoice / Delivery note" is both. "Payment reminder for invoice 7" is only the first.
            var both: Set<Int> = [process]
            for next in hits(in: line.words.map(\.plain)).dropFirst() where line.joins(first.range.upperBound, next.range.lowerBound) {
                if let other = next.process { both.insert(other) }
            }
            return (index, both)
        }
        return nil
    }

    /// "Invoice no.: 7" or "Subject: invoice" mentions a kind, it is not the title.
    private func isLabel(_ hit: Hit, of line: Line) -> Bool {
        let end = min(hit.range.upperBound + 1, line.words.count)
        return (0..<end).contains { line.hasColon(after: $0) }
    }

    private func hits(in words: [String]) -> [Hit] {
        var hits: [Hit] = []
        var at = 0
        while at < words.count {
            if let phrase = phrases[words[at]]?.first(where: { words[at...].starts(with: $0.words) }) {
                hits.append(Hit(process: phrase.process, range: at..<at + phrase.words.count))
                at += phrase.words.count
            } else {
                at += 1
            }
        }
        return hits
    }

    private func mentioned() -> Set<Int> {
        Set(hits(in: lines.flatMap { $0.words.map(\.plain) }).compactMap(\.process))
    }

    // MARK: Labels

    private func readLabels(title: Int?) -> [Int: Found] {
        var found: [Int: Found] = [:]
        func add(_ label: Label, _ line: Line, at start: Int) {
            guard found[label.process]?.labels[label.field] == nil else { return }
            found[label.process, default: Found()].labels[label.field] = line.text(start..<start + label.words.count)
            found[label.process]?.order.append(label.field)
            if label.isKey { found[label.process]?.hasKey = true }
        }
        for (index, line) in lines.enumerated() {
            let words = line.words.map(\.plain)
            for start in words.indices {
                // "Commission statement" is the kind of paper again, not the labels "Commission" and "Statement".
                let kind = phrases[words[start]]?.first { words[start...].starts(with: $0.words) }?.words.count ?? 0
                for label in longest(in: words, at: start) where label.words.count >= kind {
                    let end = start + label.words.count
                    if start == 0, let row = headerRow(words, of: label.process) {
                        for (label, at) in row { add(label, line, at: at) }
                    } else if stands(label, in: line, start: start, end: end, isTitle: index == title) {
                        add(label, line, at: start)
                    }
                }
            }
        }
        return found
    }

    /// A label is a label, not a word in a sentence: alone on its line, before a colon, or before a value.
    private func stands(_ label: Label, in line: Line, start: Int, end: Int, isTitle: Bool) -> Bool {
        let hasValue = end < line.words.count
        if line.hasColon(after: end - 1) {
            guard line.words.count <= 16 else { return false }
            // "Due date: 3 May" has no label "Date". A second label on a line follows a number or has two words.
            return start == 0 || (hasValue && (label.words.count > 1 || line.hasDigit(start - 1)))
        }
        guard start == 0 else { return false }
        if !hasValue { return !isTitle && !line.endsWithExclamation }
        return line.words.count <= 8 && line.valueFollows(end - 1, needsDigit: label.isKey)
    }

    /// The longest label of every process that starts here.
    private func longest(in words: [String], at start: Int) -> [Label] {
        guard let here = labels[words[start]] else { return [] }
        var seen: Set<Int> = []
        return here.filter { words[start...].starts(with: $0.words) && seen.insert($0.process).inserted }
    }

    /// "Invoice Supplier Date Amount": a line of nothing but labels of one process.
    private func headerRow(_ words: [String], of process: Int) -> [(Label, Int)]? {
        var row: [(Label, Int)] = []
        var at = 0
        while at < words.count {
            guard let label = longest(in: words, at: at).first(where: { $0.process == process }) else { return nil }
            row.append((label, at))
            at += label.words.count
        }
        return Set(row.map(\.0.field)).count > 1 ? row : nil
    }
}

/// One line, or one column of a line, as words and what lies between them.
private struct Line {
    struct Word {
        let plain: String
        let range: Range<Substring.Index>
    }
    let raw: Substring
    let words: [Word]

    /// A tab, a bar or a wide gap starts a new column.
    static func parts(of line: Substring) -> [Line] {
        var parts: [Line] = []
        var start = line.startIndex
        var spaces: Substring.Index?
        func close(_ end: Substring.Index) {
            let one = Line(line[start..<end])
            if !one.words.isEmpty { parts.append(one) }
        }
        var at = line.startIndex
        while at < line.endIndex {
            let next = line.index(after: at)
            let character = line[at]
            if character == "\t" || character == "|" {
                close(at)
                start = next
                spaces = nil
            } else if character.isWhitespace {
                if let first = spaces, start <= first {
                    close(first)
                    start = next
                } else {
                    spaces = spaces ?? at
                }
            } else {
                spaces = nil
            }
            at = next
        }
        close(line.endIndex)
        return parts
    }

    private init(_ raw: Substring) {
        self.raw = raw
        words = raw.split { !$0.isLetter && !$0.isNumber }
            .map { Word(plain: KnownProcess.Field.plain(String($0)), range: $0.startIndex..<$0.endIndex) }
            .filter { !$0.plain.isEmpty }
    }

    /// What stands between this word and the next one, or the end.
    private func gap(after word: Int) -> Substring {
        raw[words[word].range.upperBound..<(word + 1 < words.count ? words[word + 1].range.lowerBound : raw.endIndex)]
    }

    func hasColon(after word: Int) -> Bool { gap(after: word).contains(":") }

    func hasDigit(_ word: Int) -> Bool { words[word].plain.contains(where: \.isNumber) }

    func text(_ range: Range<Int>) -> String {
        guard let first = range.first, let last = range.last else { return "" }
        let dot = gap(after: last).first == "." ? "." : ""
        return raw[words[first].range.lowerBound..<words[last].range.upperBound] + dot
    }

    private var end: Character? { raw.last { !$0.isWhitespace } }
    var endsWithExclamation: Bool { end == "!" || end == "?" }
    var endsASentence: Bool { endsWithExclamation || end == "." || end == "," }

    func startsLikeATitle(_ word: Int) -> Bool {
        guard words.indices.contains(word) else { return false }
        let first = raw[words[word].range.lowerBound]
        return first.isUppercase || first.isNumber
    }

    /// The words before `second` and after `first` only say "and".
    func joins(_ first: Int, _ second: Int) -> Bool {
        guard first > 0, first <= second else { return false }
        if first == second { return gap(after: first - 1).contains { "/&+,".contains($0) } }
        return second == first + 1 && ["and", "und"].contains(words[first].plain)
    }

    /// "Insurer Nordlicht" and "Period 11/2026" have a value. "Commission rates rise" and "Invoice address: ..." do not.
    func valueFollows(_ word: Int, needsDigit: Bool) -> Bool {
        let next = word + 1
        guard next < words.count else { return false }
        if !needsDigit, gap(after: word).contains(where: { ".,;!?".contains($0) }) { return false }
        for near in next...min(next + 1, words.count - 1) where hasColon(after: near) && !hasDigit(near) { return false }
        let value = raw[words[next].range.lowerBound...].prefix { !$0.isWhitespace }
        guard let first = value.first else { return false }
        return needsDigit ? value.contains(where: \.isNumber) : first.isUppercase || first.isNumber
    }
}
