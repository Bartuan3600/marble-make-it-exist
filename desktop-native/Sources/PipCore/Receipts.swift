import Foundation

/// The fields of a saved item that Pip compares at read-back and again before Undo
/// (for a reminder: title, due day, list, completed). Plain strings, so every action fits.
public typealias ItemSnapshot = [String: String]

/// What Pip did with one proposal. The receipts file is the source of truth for History and Undo.
public struct Receipt: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case pending        // about to save; the outcome is not known yet
        case saved          // saved once and read back
        case undone         // removed again by Undo (or found already gone)
        case undoRefused    // Undo refused: the item was edited by hand; it still exists
        case failed         // nothing was saved, or the saved item could not be verified
    }

    public var proposalID: String
    /// Later proposals for the same thing that were answered by this receipt instead of a second item.
    public var alsoProposals: [String]
    public var offerID: String
    // Optional so local-only receipts from earlier builds remain readable.
    public var offerRevision: Int?
    public var elapsedMS: Int?
    var pendingReport: NativeReminderAPI.Kind?
    public var caseID: String
    public var demo: Bool
    /// Which action made it ("reminder"; later "calendar-event", "mail-draft", ...).
    public var kind: String
    public var status: Status
    public var note: String
    /// One line for History, built by code from the offer's day and case id.
    public var summary: String
    /// The values Pip saved. Empty until the place (the list) is known.
    public var saved: ItemSnapshot
    public var placeName: String
    /// The item's identifier in its app (the reminder's calendarItemIdentifier).
    public var itemID: String?
    /// Whether the brain's API heard the yes (false: the watcher recorded it locally only).
    public var forwarded: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public var id: String { proposalID }

    public init(proposalID: String, offerID: String, caseID: String, demo: Bool, kind: String, status: Status,
                note: String = "", summary: String, saved: ItemSnapshot = [:], placeName: String = "",
                itemID: String? = nil, forwarded: Bool = false, at now: Date) {
        self.proposalID = proposalID
        self.alsoProposals = []
        self.offerID = offerID
        self.caseID = caseID
        self.demo = demo
        self.kind = kind
        self.status = status
        self.note = note
        self.summary = summary
        self.saved = saved
        self.placeName = placeName
        self.itemID = itemID
        self.forwarded = forwarded
        self.createdAt = now
        self.updatedAt = now
    }

    public func answers(_ proposal: String) -> Bool {
        proposalID == proposal || alsoProposals.contains(proposal)
    }

    /// Undo can still be tried: the item exists as far as Pip knows.
    public var canUndo: Bool {
        itemID != nil && (status == .saved || status == .undoRefused)
    }
}

/// A small JSON file in Application Support. Every change is written at once (atomic, 0600),
/// so a receipt survives a mail switch, a quit and a restart.
public final class ReceiptBook: @unchecked Sendable {
    public let url: URL?
    private let lock = NSLock()
    private var items: [Receipt] = []
    /// Set when an unreadable file was moved aside at load. Shown in History, never hidden.
    public private(set) var loadProblem: String?

    /// `url == nil` keeps receipts in memory only (tests).
    public init(url: URL?) {
        self.url = url
        guard let url, let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let loaded = try? decoder.decode([Receipt].self, from: data) {
            items = loaded
        } else {
            let aside = url.deletingLastPathComponent()
                .appendingPathComponent("receipts.unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            loadProblem = "The old receipts file could not be read. It was kept as \(aside.lastPathComponent)."
        }
    }

    public var all: [Receipt] {
        lock.lock(); defer { lock.unlock() }
        return items
    }

    /// Newest first.
    public var history: [Receipt] {
        all.sorted { $0.createdAt > $1.createdAt }
    }

    public func find(proposalID: String) -> Receipt? {
        lock.lock(); defer { lock.unlock() }
        return items.first { $0.answers(proposalID) }
    }

    /// A live receipt of the same kind with exactly these saved values, made for another proposal.
    public func findLive(kind: String, saved: ItemSnapshot) -> Receipt? {
        lock.lock(); defer { lock.unlock() }
        return items.first { $0.canUndo && $0.kind == kind && $0.saved == saved }
    }

    /// Insert or replace by the original proposal id, then write the file. Throws if the write fails.
    public func put(_ receipt: Receipt) throws {
        lock.lock(); defer { lock.unlock() }
        var updated = items
        if let i = updated.firstIndex(where: { $0.proposalID == receipt.proposalID }) {
            updated[i] = receipt
        } else {
            updated.append(receipt)
        }
        try write(updated)
        items = updated
    }

    private func write(_ items: [Receipt]) throws {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(items)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
