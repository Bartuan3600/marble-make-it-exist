import Foundation

// What Eti says when it noticed something and cannot help: one quiet line instead of silence.
// Plain rules and no model. A line never asks for a yes and nothing is ever written because of it.

public struct Nudge: Equatable, Sendable {
    /// What it is about. The same thing is said once.
    let about: String
    public let text: String

    /// nil: unknown work, or work Eti can do. `tables`: the open tables that could be filled.
    public init?(_ seen: Recognition, in signals: [ActivitySignal], tables: [(name: String, headers: [String])]) {
        guard let document = Self.document(in: signals)?.file else { return nil }
        switch seen {
        case .nothing:
            return nil
        case .unsure(let all):
            about = "document\n" + document.path
            text = Self.unsure(all.map(Self.kind))
        case .known(let match) where !match.process.canFinish:
            about = "document\n" + document.path
            let item = match.process.item
            let article = item.first.map { "aeiou".contains($0) } == true ? "an" : "a"
            text = "Looks like \(article) \(item). I can't finish this yet."
        case .known(let match):
            // A table that fits is no near miss, whatever else is open.
            guard match.columns == nil, !tables.contains(where: { match.process.columns(for: $0.headers) != nil }),
                  let near = tables.lazy.compactMap({ table in
                      match.process.unknownColumns(in: table.headers, of: table.name).map { (table: table, unknown: $0) }
                  }).first else { return nil }
            about = (["table", match.process.id, near.table.name] + near.table.headers).joined(separator: "\n")
            text = Self.unknown(near.unknown, in: near.table.name)
        }
    }

    /// The newest open document: the one the recognition is about.
    public static func document(in signals: [ActivitySignal]) -> (at: Date, file: URL)? {
        var newest: (at: Date, file: URL)?
        for signal in signals {
            if case .document(let file, _) = signal.what, newest.map({ signal.at >= $0.at }) ?? true {
                newest = (signal.at, file)
            }
        }
        return newest
    }

    // MARK: Words

    /// The pill has one line. What does not fit is said shorter, never cut off in the middle.
    static let longest = 55

    private static func fitting(_ lines: String...) -> String { lines.first { $0.count <= longest } ?? lines[lines.count - 1] }

    private static func short(_ name: String, _ count: Int) -> String {
        let name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return name.count <= count ? name : name.prefix(count - 1) + "…"
    }

    /// "invoice" reads better here than "supplier invoice".
    private static func kind(_ process: KnownProcess) -> String { process.documentPhrases.first ?? process.item }

    private static func unsure(_ kinds: [String]) -> String {
        guard let last = kinds.last, kinds.count > 1 else { return "Not sure yet what this document is." }
        let line = "\(kinds.dropLast().joined(separator: ", ")) or \(last)? Not sure yet."
        return fitting(line.prefix(1).uppercased() + line.dropFirst(), "Not sure yet what this document is.")
    }

    private static func unknown(_ columns: [String], in table: String) -> String {
        let name = table.contains { !$0.isWhitespace } ? short(table, 18) : "This table"
        let named = columns.filter { $0.contains { !$0.isWhitespace } }.map { short($0, 14) }
        guard named.count == columns.count else { return "\(name) has a column without a name" }
        if named.count == 1 { return "\(name) has a column I don't know: \(named[0])" }
        return fitting("\(name) has columns I don't know: \(named.joined(separator: ", "))",
                       "\(name) has \(named.count) columns I don't know")
    }
}

extension KnownProcess {
    /// The columns that keep this table from being the log of this work. nil: it is not its log, or it
    /// has no such column. The ID and one more column must be there, and the name fits or most columns do.
    func unknownColumns(in headers: [String], of table: String) -> [String]? {
        guard !isLearned else { return nil }      // learned for one table: others are simply other tables
        let found = headers.map { field(for: $0)?.name }
        let known = Set(found.compactMap { $0 })
        let unknown = zip(found, headers).filter { $0.0 == nil }.map(\.1)
        guard let key, known.contains(key.name), known.count > 1, !unknown.isEmpty else { return nil }
        let words = Set(Field.plain(table).split(separator: " "))
        let named = tableWords.contains { word in
            let wanted = Field.plain(word).split(separator: " ")
            return !wanted.isEmpty && wanted.allSatisfy(words.contains)
        }
        return named || known.count * 2 > headers.count ? unknown : nil
    }
}

/// Says each thing once, and only when it was there at two looks in a row: a document that is only
/// passed by, or a table that decides a moment later, is not worth a line.
public struct NudgeBook: Sendable {
    private var told: Set<String> = []
    private var last: Nudge?

    public init() {}

    /// `free`: nothing else is on the pill and the person is not typing. What waits is said later.
    public mutating func next(_ nudge: Nudge?, free: Bool) -> Nudge? {
        let steady = nudge != nil && nudge == last
        last = nudge
        guard let nudge, steady, free, told.insert(nudge.about).inserted else { return nil }
        return nudge
    }
}
