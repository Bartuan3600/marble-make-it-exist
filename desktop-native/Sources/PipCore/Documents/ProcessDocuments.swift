import Foundation

/// Read-only source: the PDFs of one known process, each worded in its own way, one row per file.
/// The columns are the fields of the process. A file that does not fit is left out and named, never guessed.
public struct ProcessDocuments: TableReader {
    public struct Skipped: Equatable, Sendable {
        public let file: URL
        /// "another kind of document", "no Commission", "two values for Period"
        public let reason: String
    }

    public struct Reading: Equatable, Sendable {
        public let rows: [(file: URL, values: [String])]
        public let skipped: [Skipped]

        public static func == (a: Self, b: Self) -> Bool {
            a.skipped == b.skipped && a.rows.map(\.file) == b.rows.map(\.file) && a.rows.map(\.values) == b.rows.map(\.values)
        }
    }

    public let process: KnownProcess
    public let files: [URL]

    public init(process: KnownProcess, files: [URL]) throws {
        var seen = Set<URL>()
        let files = files.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
        guard process.key != nil, !files.isEmpty, files.count <= PDFFields.maxFiles,
              files.allSatisfy(\.isFileURL) else { throw DocumentFailure.invalid }
        self.process = process
        self.files = files
    }

    /// Reads the files as they are now. Throws when none of them can be used.
    public func read() throws -> TableState {
        try state(of: reading())
    }

    public static let otherKind = "another kind of document"

    /// The same table from a reading that was made before.
    public func state(of reading: Reading) throws -> TableState {
        let rows = reading.rows
        guard !rows.isEmpty else { throw DocumentFailure.unsupported }
        return TableState(documentID: files[0].deletingLastPathComponent().path, sheet: "PDF", table: process.items,
                          headers: process.fields.map(\.name), rows: rows.map(\.values))
    }

    /// The rows with their files, and the files left out with the reason, as they are now.
    public func reading() -> Reading {
        var rows: [(file: URL, values: [String])] = []
        var skipped: [Skipped] = []
        for file in files {
            switch Self.values(of: file, process) {
            case .success(let values): rows.append((file, values))
            case .failure(let problem): skipped.append(Skipped(file: file, reason: problem.reason))
            }
        }
        let key = process.fields.firstIndex(where: \.isKey)!
        let uses = Dictionary(grouping: rows) { KnownProcess.Field.plain($0.values[key]) }
        for (file, values) in rows where uses[KnownProcess.Field.plain(values[key])]!.count > 1 {
            skipped.append(Skipped(file: file, reason: "\(values[key]) is in more than one file"))
        }
        rows.removeAll { uses[KnownProcess.Field.plain($0.values[key])]!.count > 1 }
        // By number, as a person would write them down, not by file name.
        rows.sort { $0.values[key].localizedStandardCompare($1.values[key]) == .orderedAscending }
        return Reading(rows: rows, skipped: files.compactMap { file in skipped.first { $0.file == file } })
    }

    // MARK: One file

    struct Problem: Error, Equatable { let reason: String }

    static func values(of file: URL, _ process: KnownProcess) -> Result<[String], Problem> {
        guard file.pathExtension.lowercased() == "pdf" else { return .failure(Problem(reason: "not a PDF")) }
        guard let text = try? PDFFields.text(of: file) else { return .failure(Problem(reason: "cannot be read")) }
        return values(in: text, process)
    }

    /// The fields in order, if the text is this kind of document and says each of them once.
    static func values(in text: String, _ process: KnownProcess) -> Result<[String], Problem> {
        let text = text.precomposedStringWithCompatibilityMapping
        let plain = " \(KnownProcess.Field.plain(text)) "
        guard plain.contains(where: { $0 != " " }) else { return .failure(Problem(reason: "has no text")) }
        // The same rules as for the open document, so that a reminder or a credit note next to it adds no row.
        guard process.documentPhrases.map(KnownProcess.Field.plain).contains(where: { !$0.isEmpty && plain.contains(" \($0) ") }),
              ProcessMatcher.isKind(process, text) else { return .failure(Problem(reason: ProcessDocuments.otherKind)) }

        let found = LabelledText(process).read(text)
        var values: [String] = []
        for field in process.fields {
            let readings = Set(found.filter { $0.field == field.name }.map(\.value))
            guard let value = readings.first else { return .failure(Problem(reason: "no \(field.name)")) }
            guard !readings.contains(.unclear) else { return .failure(Problem(reason: "\(field.name) is unclear")) }
            guard readings.count == 1, case .text(let text) = value else {
                return .failure(Problem(reason: "two values for \(field.name)"))
            }
            values.append(text)
        }
        return .success(values)
    }
}

/// Finds the labels of one process in plain text. A value stands after its label on the same line, or below it.
/// Nothing in the middle of a sentence counts, so a table of policies or a letter text does not add values.
struct LabelledText {
    enum Value: Hashable { case text(String), unclear }
    struct Found: Equatable { let field: String; let value: Value }

    private let process: KnownProcess
    private let longest: Int

    init(_ process: KnownProcess) {
        self.process = process
        longest = process.fields.flatMap { [$0.name] + $0.aliases }
            .map { KnownProcess.Field.plain($0).split(separator: " ").count }.max() ?? 1
    }

    func read(_ text: String) -> [Found] {
        let lines = text.split(whereSeparator: \.isNewline).map { Self.words(String($0)) }.filter { !$0.isEmpty }
        let labels = lines.map(onlyLabels)
        var out: [Found] = []
        var i = 0
        while i < lines.count {
            guard let here = labels[i] else {
                out += pairs(lines[i]) ?? []
                i += 1
                continue
            }
            if here.count > 1 {
                // A row of labels with rows of values below it. More than one row: the values contradict each other.
                i += 1
                while i < lines.count, labels[i] == nil, let row = split(lines[i], for: here) {
                    out += row
                    i += 1
                }
                continue
            }
            // Labels below each other, then as many values. Often it is one label and one value.
            var end = i
            while end < lines.count, labels[end]?.count == 1 { end += 1 }
            let run = labels[i..<end].map { $0![0] }
            let below = lines[end...].prefix(run.count)
            let values = zip(run, below).compactMap { field, words in Self.value(words, for: field, sure: false) }
            if below.count == run.count, values.count == run.count {
                out += zip(run, values).map { Found(field: $0.name, value: $1) }
                i = end + run.count
            } else {
                if let next = below.first, let value = Self.value(next, for: run.last!, sure: false) {
                    out.append(Found(field: run.last!.name, value: value))
                    end += 1
                }
                i = end
            }
        }
        return out
    }

    /// Words, with the colon after a label as a word of its own. "10:30" stays whole.
    static func words(_ line: String) -> [String] {
        var spaced = ""
        let characters = Array(line)
        for (i, c) in characters.enumerated() {
            let inTime = i > 0 && i + 1 < characters.count && characters[i - 1].isNumber && characters[i + 1].isNumber
            spaced += c == ":" && !inTime ? " : " : String(c)
        }
        return spaced.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The longest label that starts at this word, and where its value starts.
    private func label(_ words: [String], at start: Int) -> (field: KnownProcess.Field, end: Int, colon: Bool)? {
        for count in stride(from: min(longest, words.count - start), to: 0, by: -1) {
            let part = words[start..<start + count]
            guard part.allSatisfy({ !KnownProcess.Field.plain($0).isEmpty }),
                  let field = process.field(for: part.joined(separator: " ")) else { continue }
            var end = start + count
            while end < words.count, words[end].allSatisfy({ "#._|".contains($0) }) { end += 1 }   // "Amount ..... €5.00"
            let colon = end < words.count && words[end] == ":"
            return (field, colon ? end + 1 : end, colon)
        }
        return nil
    }

    /// The fields of a line that is nothing but labels.
    private func onlyLabels(_ words: [String]) -> [KnownProcess.Field]? {
        var out: [KnownProcess.Field] = []
        var at = 0
        while at < words.count {
            guard let next = label(words, at: at) else { return nil }
            out.append(next.field)
            at = next.end
        }
        return out
    }

    /// "Label: value", "Label value", or several of them side by side. The line must start with a label.
    private func pairs(_ words: [String]) -> [Found]? {
        guard words.count <= 80, label(words, at: 0) != nil else { return nil }
        // From the right, so that each end of a value is looked at once.
        var from: [Int: (found: [Found], colon: Bool)] = [:]
        for start in words.indices.reversed() {
            guard let label = label(words, at: start), label.end < words.count else { continue }
            for end in label.end + 1...words.count {
                let rest = from[end]
                guard end == words.count || rest.map({ $0.colon || !$0.found.contains { $0.value == .unclear } }) == true,
                      let value = Self.value(Array(words[label.end..<end]), for: label.field, sure: label.colon) else { continue }
                from[start] = ([Found(field: label.field.name, value: value)] + (rest?.found ?? []), label.colon)
                break
            }
        }
        return from[0]?.found
    }

    /// One row of values below a row of labels. nil: no such row. Two ways to read it, or none for certain: unclear.
    private func split(_ words: [String], for fields: [KnownProcess.Field]) -> [Found]? {
        guard words.count <= 24, fields.count <= 6 else { return nil }
        func ways(_ at: Int, _ index: Int, certain: Bool) -> [[Found]] {
            if index == fields.count { return at == words.count ? [[]] : [] }
            guard at < words.count else { return [] }
            var out: [[Found]] = []
            for end in at + 1...words.count {
                guard let value = Self.value(Array(words[at..<end]), for: fields[index], sure: false),
                      !certain || value != .unclear else { continue }
                out += ways(end, index + 1, certain: certain).map { [Found(field: fields[index].name, value: value)] + $0 }
                if out.count > 1 { break }
            }
            return out
        }
        let found = ways(0, 0, certain: true)
        if found.count == 1 { return found[0] }
        return found.isEmpty && ways(0, 0, certain: false).isEmpty ? nil : fields.map { Found(field: $0.name, value: .unclear) }
    }

    // MARK: Values

    enum Kind: String, Codable, CaseIterable, Sendable {
        case amount, day, month, key, name
        /// Exactly as the document writes it. Only for learned work.
        case text
    }

    /// The one place that decides what a field holds: by the field's own name, not by the label in the document.
    private static func kind(_ field: KnownProcess.Field) -> Kind {
        if let kind = field.kind { return kind }
        if field.isKey { return .key }
        switch field.name {
        case "Commission", "Amount": return .amount
        case "Period": return .month
        case "Date": return .day
        default: return .name
        }
    }

    /// nil: these words are not a value of this field. `sure`: a colon says that they are meant to be one.
    static func value(_ words: [String], for field: KnownProcess.Field, sure: Bool) -> Value? {
        let text = words.joined(separator: " ")
        let figures = text.contains(where: \.isNumber) && words.allSatisfy { word in
            WrittenValue.codes.contains(word.uppercased()) || word.allSatisfy { $0.isNumber || ".,/-–'€$£".contains($0) }
        }
        let bareYear = !sure && words.count == 1 && WrittenValue.year(text) != nil   // "Commission 2026" is a title
        let written: String?
        switch kind(field) {
        case .key: written = bareYear ? nil : number(words)
        case .amount: if bareYear { return nil } else { written = WrittenValue.amount(text) }
        case .month: written = WrittenValue.month(text)
        case .day: written = WrittenValue.day(text)
        case .name: written = name(words, sure: sure)
        case .text: written = words.contains(":") || (!sure && words.count > 6) ? nil : text
        }
        if let written, written.count <= 256 { return .text(written) }
        switch kind(field) {
        case .key, .name, .text: return sure ? .unclear : nil
        case .amount, .month, .day: return sure || figures ? .unclear : nil
        }
    }

    /// "COM-1102", "COM 1102". Not a date or an amount.
    private static func number(_ words: [String]) -> String? {
        let text = words.joined(separator: " ")
        let parts = words.allSatisfy { word in
            word.contains(where: \.isNumber) || (word.count <= 5 && word.allSatisfy { !$0.isLetter || $0.isUppercase } && word != ":")
        }
        guard parts, text.contains(where: \.isNumber), !WrittenValue.hasCurrency(text),
              WrittenValue.month(text) == nil, WrittenValue.day(text) == nil,
              CellAmount(text) == nil || text.allSatisfy(\.isNumber) else { return nil }
        let bare = text.drop { "# ".contains($0) }
        return bare.isEmpty ? nil : String(bare)
    }

    /// A company name. Without a colon it has to look like one, so that a sentence is not read.
    private static func name(_ words: [String], sure: Bool) -> String? {
        let text = words.joined(separator: " ")
        guard !words.contains(":"), text.contains(where: \.isLetter) else { return nil }
        if sure { return text }
        let small = ["&", "+", "-", "und", "and", "of", "der", "die", "für", "for", "de", "van", "von"]
        guard words.count <= 6, !small.contains(words[0]), !WrittenValue.hasCurrency(text),
              WrittenValue.month(text) == nil, WrittenValue.day(text) == nil,
              words.allSatisfy({ small.contains($0) || $0.first!.isUppercase || $0.first!.isNumber }) else { return nil }
        return text
    }
}

/// One way to write amounts, months and days, whatever the document uses. nil: not readable for certain.
enum WrittenValue {
    static let codes = ["EUR", "USD", "GBP", "CHF"]

    static func hasCurrency(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.generalCategory == .currencySymbol }
            || text.split(separator: " ").contains { codes.contains($0.uppercased()) }
    }

    /// "1.240,00 EUR", "EUR 1,240.00" and "€ 1.240,00" become "€1,240.00". "1.240" could be two amounts: nil.
    static func amount(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespaces)
        var code: String?
        for name in codes {
            if text.uppercased().hasPrefix(name) { text.removeFirst(3); code = name; break }
            if text.uppercased().hasSuffix(name) { text.removeLast(3); code = name; break }
        }
        guard let amount = CellAmount(text.trimmingCharacters(in: .whitespaces)), amount.value < 1e12 else { return nil }
        let unit: String
        switch (code, amount.unit) {
        case (nil, let symbol): unit = symbol ?? ""
        case ("EUR", nil), ("EUR", "€"): unit = "€"
        case (let code?, nil): unit = code + " "
        default: return nil
        }
        let cents = Int((amount.value * 100).rounded())
        var whole = String(cents / 100), groups: [String] = []
        while whole.count > 3 { groups.insert(String(whole.suffix(3)), at: 0); whole.removeLast(3) }
        return unit + ([whole] + groups).joined(separator: ",") + String(format: ".%02d", cents % 100)
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let names: [[String]] = [
        ["jan", "january", "januar"], ["feb", "february", "februar"], ["mar", "march", "marz", "mrz"], ["apr", "april"],
        ["may", "mai"], ["jun", "june", "juni"], ["jul", "july", "juli"], ["aug", "august"], ["sep", "sept", "september"],
        ["oct", "october", "okt", "oktober"], ["nov", "november"], ["dec", "december", "dez", "dezember"]]

    private static func monthNumber(_ word: String) -> Int? {
        let plain = KnownProcess.Field.plain(word)
        return names.firstIndex { $0.contains(plain) }.map { $0 + 1 }
    }

    /// "2026" only, so that "26" is never read as a year or a day.
    static func year(_ text: String) -> Int? {
        guard text.count == 4, let year = number(text), (1900...2099).contains(year) else { return nil }
        return year
    }

    private static func number(_ text: String) -> Int? {
        (1...4).contains(text.count) && text.allSatisfy { $0.isASCII && $0.isNumber } ? Int(text) : nil
    }

    private static func parts(_ text: String, _ separator: Character) -> [String] {
        text.split(separator: separator, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// "November 2026", "11/2026", "2026-11" and "01.11.2026 - 30.11.2026" become "Nov 2026".
    /// A part of a month, a quarter or a single day is not a month: nil.
    static func month(_ text: String) -> String? {
        let text = text.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
            .trimmingCharacters(in: .whitespaces)
        var found: (year: Int, month: Int)?
        let words = text.split(separator: " ").map(String.init)
        if words.count == 2, let month = monthNumber(words[0]), let year = year(words[1]) { found = (year, month) }
        for separator in "/.-" where found == nil {
            let p = parts(text, separator)
            guard p.count == 2 else { continue }
            if let year = year(p[1]), p[0].count <= 2, let month = number(p[0]) { found = (year, month) }
            if let year = year(p[0]), p[1].count == 2, let month = number(p[1]) { found = (year, month) }
        }
        if found == nil {
            for separator in [" - ", " to ", " bis ", "-"] {
                let ends = text.components(separatedBy: separator)
                guard ends.count == 2, let first = date(ends[0]), let last = date(ends[1]) else { continue }
                guard first.day == 1, first.year == last.year, first.month == last.month,
                      last.day == length(last.year, last.month) else { return nil }
                found = (first.year, first.month)
                break
            }
        }
        guard let found, (1...12).contains(found.month) else { return nil }
        return "\(months[found.month - 1]) \(found.year)"
    }

    /// "3 November 2026" and "03.11.2026" become "2026-11-03". "03/11/2026" could be two days: nil.
    static func day(_ text: String) -> String? {
        date(text).map { String(format: "%04d-%02d-%02d", $0.year, $0.month, $0.day) }
    }

    private static func date(_ text: String) -> (year: Int, month: Int, day: Int)? {
        let text = text.trimmingCharacters(in: .whitespaces)
        func checked(_ y: Int?, _ m: Int?, _ d: Int?) -> (year: Int, month: Int, day: Int)? {
            guard let y, let m, let d, (1...12).contains(m), d >= 1, d <= length(y, m) else { return nil }
            return (y, m, d)
        }
        let iso = parts(text, "-"), dots = parts(text, "."), slashes = parts(text, "/")
        if iso.count == 3 { return iso[0].count == 4 ? checked(year(iso[0]), number(iso[1]), number(iso[2])) : nil }
        if dots.count == 3, let y = year(dots[2]) { return checked(y, number(dots[1]), number(dots[0])) }
        if slashes.count == 3 {
            guard let y = year(slashes[2]), let a = number(slashes[0]), let b = number(slashes[1]),
                  a == b || a > 12 || b > 12 else { return nil }
            return a > 12 ? checked(y, b, a) : checked(y, a, b)
        }
        let words = text.split { $0 == " " || $0 == "," }.map { $0.hasSuffix(".") ? String($0.dropLast()) : String($0) }
        guard words.count == 3, let y = year(words[2]) else { return nil }
        if let m = monthNumber(words[1]) { return checked(y, m, number(words[0])) }
        return monthNumber(words[0]).flatMap { checked(y, $0, number(words[1])) }
    }

    private static func length(_ year: Int, _ month: Int) -> Int {
        if month == 2 { return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28 }
        return [4, 6, 9, 11].contains(month) ? 30 : 31
    }
}
