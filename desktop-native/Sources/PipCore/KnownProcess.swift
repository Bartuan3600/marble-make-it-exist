import Foundation

// The shared words of recognition: what a known process is, what Eti noticed in the last minute, and
// what a match says. The library is in ProcessLibrary.swift, the matching in ProcessMatcher.swift.
// Everything here is plain data. No model decides anything.

/// Work Eti knows before the person starts it: how to notice it, its fields and its steps.
public struct KnownProcess: Equatable, Identifiable, Sendable {
    /// One value of the work. The same field has many names: "Statement no.", "Abrechnungsnr.".
    public struct Field: Equatable, Sendable {
        /// The name Eti uses for the column everywhere.
        public let name: String
        /// Other labels for the same field, in documents and in table headers. Compared without case.
        public let aliases: [String]
        /// The field whose value names one case, such as the statement number. Exactly one per process.
        public let isKey: Bool
        /// What the field holds. nil: its name says it ("Amount", "Date").
        var kind: LabelledText.Kind?
        /// Work learned from the person: the column they filled. Then only this column counts, not the labels.
        var header: String?

        public init(_ name: String, aliases: [String] = [], isKey: Bool = false) {
            self.name = name
            self.aliases = aliases
            self.isKey = isKey
        }

        func fills(_ column: String) -> Bool { header.map { Self.plain($0) == Self.plain(column) } ?? means(column) }

        public func means(_ label: String) -> Bool {
            let wanted = Self.plain(label)
            return !wanted.isEmpty && ([name] + aliases).contains { Self.plain($0) == wanted }
        }

        /// "Statement No.:" and "statement no" are the same label.
        public static func plain(_ label: String) -> String {
            let folded = label.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return folded.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
    }

    public struct Step: Equatable, Sendable {
        public enum Owner: Equatable, Sendable { case eti, you }
        public enum Work: Equatable, Sendable {
            /// Read the documents of this kind that lie next to the one the person opened.
            case readDocuments
            /// Fill the table, with a read-back of every row and Undo.
            case fillTable
            /// Open a prepared mail. Never sent.
            case draftMail
            /// Something the person does.
            case person
        }
        public let owner: Owner
        public let work: Work
        /// A few words, such as "Read the statements".
        public let text: String

        public init(_ owner: Owner, _ work: Work, _ text: String) {
            self.owner = owner
            self.work = work
            self.text = text
        }
    }

    public let id: String
    /// "Log commission statements"
    public let name: String
    /// What one document is called: "statement", "statements".
    public let item: String
    public let items: String
    /// Phrases that only this kind of document has. One of them must be there.
    public let documentPhrases: [String]
    /// Words in the name of the table it goes to, such as "commission". Helps, but is never enough.
    public let tableWords: [String]
    public let fields: [Field]
    public let steps: [Step]
    /// Eti can take it over. false: it only knows the name and the steps.
    public let canFinish: Bool

    public init(id: String, name: String, item: String, items: String, documentPhrases: [String], tableWords: [String],
                fields: [Field], steps: [Step], canFinish: Bool) {
        self.id = id
        self.name = name
        self.item = item
        self.items = items
        self.documentPhrases = documentPhrases
        self.tableWords = tableWords
        self.fields = fields
        self.steps = steps
        self.canFinish = canFinish
    }

    /// The person showed Eti this work (`HabitBook`). It is not one of the samples in the library.
    public var isLearned: Bool { id.hasPrefix(Self.learned) }
    static let learned = "learned:"

    public var key: Field? { fields.first(where: \.isKey) }

    /// The one field a label stands for. nil: none, or more than one.
    public func field(for label: String) -> Field? {
        let found = fields.filter { $0.means(label) }
        return found.count == 1 ? found[0] : nil
    }

    /// Which field fills which column of a table. nil: a column is unknown, used twice, or the key is missing.
    public func columns(for headers: [String]) -> [TablePreview.Column]? {
        let found = headers.map { header -> String? in
            let fits = fields.filter { $0.fills(header) }
            return fits.count == 1 ? fits[0].name : nil
        }
        guard !headers.isEmpty, !found.contains(nil), Set(found).count == headers.count,
              let key, found.contains(key.name) else { return nil }
        return zip(found, headers).map { TablePreview.Column(source: $0!, destination: $1) }
    }
}

/// One thing Eti noticed. Kept in memory for a short time, never written to disk and never logged.
public struct ActivitySignal: Equatable, Sendable {
    public enum What: Equatable, Sendable {
        /// An app came to the front, with its window title if macOS tells it.
        case window(title: String)
        /// A document is open in front: its file and its text.
        case document(file: URL, text: String)
        /// A table is open in front: its name and its headers.
        case table(name: String, headers: [String])
    }
    public let at: Date
    /// "com.apple.Preview"
    public let bundleID: String
    public let what: What

    public init(at: Date, bundleID: String, what: What) {
        self.at = at
        self.bundleID = bundleID
        self.what = what
    }
}

/// What the last minute looks like.
public enum Recognition: Equatable, Sendable {
    /// Unknown work, or not enough to tell. Eti stays quiet.
    case nothing
    /// Two processes fit equally well. Eti may ask which one, never guess.
    case unsure([KnownProcess])
    case known(ProcessMatch)
}

public struct ProcessMatch: Equatable, Sendable {
    public let process: KnownProcess
    /// Why, in words the person can check: "Open: Nordlicht.pdf, a commission statement". Never a percentage.
    public let reasons: [String]
    /// The document that started it, if one was open.
    public let document: URL?
    /// The headers of the open table, if one was open and every column is known.
    public let columns: [TablePreview.Column]?

    public init(process: KnownProcess, reasons: [String], document: URL?, columns: [TablePreview.Column]?) {
        self.process = process
        self.reasons = reasons
        self.document = document
        self.columns = columns
    }
}
