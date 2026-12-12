import Foundation
import PDFKit

/// What Eti noticed in the last minute and a half. In memory only: not Codable, never written, never logged.
public struct ActivityLog: Sendable {
    public static let keep: TimeInterval = 90
    public static let limit = 40

    /// Oldest first.
    private var signals: [ActivitySignal] = []

    public init() {}

    /// The same document, the same table or the window that is still in front only gets its time refreshed.
    /// Returns true when there is something new to look at.
    @discardableResult
    public mutating func add(_ signal: ActivitySignal) -> Bool {
        let newest = max(signal.at, signals.last?.at ?? signal.at)
        prune(now: newest)
        var at = signal.at
        var isNew = true
        let front = signals.lastIndex(where: \.isWindow)
        if let index = signals.indices.last(where: { Self.same(signals[$0], signal, newestWindow: $0 == front) }) {
            at = max(at, signals[index].at)
            isNew = signals[index].what != signal.what
            signals.remove(at: index)
        }
        // A slow PDF may arrive after a later signal: it goes where it was seen.
        let place = signals.lastIndex { $0.at <= at }.map { $0 + 1 } ?? 0
        signals.insert(ActivitySignal(at: at, bundleID: signal.bundleID, what: signal.what), at: place)
        prune(now: newest)
        // Titles that change all the time must not push out a document.
        while signals.count > Self.limit { signals.remove(at: signals.firstIndex(where: \.isWindow) ?? 0) }
        return isNew
    }

    /// What is not older than 90 seconds, oldest first.
    public func recent(now: Date = Date()) -> [ActivitySignal] {
        signals.filter { now.timeIntervalSince($0.at) < Self.keep }
    }

    /// Forgets what is too old.
    public mutating func prune(now: Date) { signals = recent(now: now) }

    public mutating func clear() { signals = [] }

    private static func same(_ old: ActivitySignal, _ new: ActivitySignal, newestWindow: Bool) -> Bool {
        switch (old.what, new.what) {
        case let (.document(a, _), .document(b, _)): return a == b
        case (.table, .table): return old.bundleID == new.bundleID && old.what == new.what
        case (.window, .window): return newestWindow && old.bundleID == new.bundleID && old.what == new.what
        default: return false
        }
    }

    /// The PDFs in the folder of the opened one, by name as in Finder, the opened one always among them.
    /// No subfolders, hidden files or links. Blocking: call it off the main thread.
    public static func siblings(of file: URL, limit: Int = 50) -> [URL] {
        let file = file.standardizedFileURL
        let folder = file.deletingLastPathComponent()
        guard limit > 0, isPlainPDF(file) else { return [] }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var found: [URL] = []
        for name in names where found.count < limit {
            let url = folder.appendingPathComponent(name)
            if url.path == file.path || (isPlainPDF(url) && !isHidden(url)) { found.append(url) }
        }
        if !found.contains(where: { $0.path == file.path }) {
            found = found.prefix(limit - 1) + [file]
        }
        return found
    }

    /// A real file that ends in .pdf: no folder, no link.
    static func isPlainPDF(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == "pdf"
            && (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    private static func isHidden(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix(".") || (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true
    }
}

private extension ActivitySignal {
    var isWindow: Bool { if case .window = what { true } else { false } }
}

/// The text of one opened PDF, read-only and with limits.
public enum OpenedPDF {
    public static let maxPages = 20   // as PDFFields: what Eti could not read later, it does not offer
    public static let maxBytes = 20_000_000
    public static let maxCharacters = 200_000

    /// One state of a file. A new size or date means: read it again.
    public struct Version: Equatable, Sendable {
        public let file: URL
        let bytes: Int
        let modified: Date

        /// nil: not a local PDF file.
        public init?(of file: URL) {
            var url = file.standardizedFileURL
            url.removeAllCachedResourceValues()
            guard ActivityLog.isPlainPDF(url),
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let bytes = values.fileSize, let modified = values.contentModificationDate else { return nil }
            self.file = url
            self.bytes = bytes
            self.modified = modified
        }
    }

    /// The file an app names as its document ("file:///Users/lena/Nordlicht.pdf"). nil: not a PDF on this Mac.
    public static func file(named document: String) -> URL? {
        guard let url = URL(string: document), url.isFileURL, ["", "localhost"].contains(url.host ?? ""),
              let path = (url as NSURL).filePathURL, path.pathExtension.lowercased() == "pdf" else { return nil }
        return path.standardizedFileURL
    }

    /// nil: broken, encrypted, too large, or without any text. Blocking: call it off the main thread.
    public static func text(of version: Version) -> String? {
        guard version.bytes <= maxBytes, let doc = PDFDocument(url: version.file),
              !doc.isEncrypted, !doc.isLocked, (1...maxPages).contains(doc.pageCount) else { return nil }
        var text = ""
        for index in 0..<doc.pageCount where text.count < maxCharacters {
            guard let page = doc.page(at: index)?.string, !page.isEmpty else { continue }
            text += (text.isEmpty ? "" : "\n") + page
        }
        guard !text.allSatisfy(\.isWhitespace) else { return nil }
        return String(text.prefix(maxCharacters))
    }
}

public extension ActivitySignal {
    /// A document Eti could read, of any kind.
    var isDocument: Bool { if case .document = what { true } else { false } }
}
