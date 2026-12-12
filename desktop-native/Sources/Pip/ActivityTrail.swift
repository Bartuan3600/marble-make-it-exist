import AppKit
import ApplicationServices
import PipCore

/// Notices which app, window and PDF are in front, about once a second, and keeps it for 90 seconds in
/// memory (`ActivityLog`). From a window only its title and the file it shows are read, never its text or
/// a field. The text comes from the PDF file itself. Without Accessibility nothing is read; never prompts.
@MainActor
final class ActivityTrail {
    private struct Front: Sendable {
        var title: String
        var document: String?
    }

    static let interval = 1.0

    /// Password apps and macOS's own login and password windows: not even the title.
    private static let secret = [
        "com.apple.passwords", "com.apple.keychainaccess", "com.apple.loginwindow", "com.apple.securityagent",
        "com.1password.", "com.agilebits.", "com.bitwarden.", "com.lastpass.", "com.dashlane.", "org.keepassxc.",
        "com.keepassium.", "com.markmcguill.strongbox", "com.callpod.keepermac", "in.sinew.enpass", "me.proton.pass",
        "com.nordpass.",
    ]

    private(set) var log = ActivityLog()
    /// A new window, document or table, or new contents. Not called when only a time was refreshed.
    var onChange: () -> Void = {}
    /// Asked with the bundle ID before anything is read from an app.
    var allows: (String) -> Bool = { _ in true }

    private var task: Task<Void, Never>?
    private var reading: Task<Void, Never>?
    /// The versions whose text is in the log.
    private var versions: [URL: OpenedPDF.Version] = [:]
    /// Gave no text. Tried again when the person comes back to it.
    private var failed: OpenedPDF.Version?

    var isRunning: Bool { task != nil }

    func start() {
        guard task == nil else { return }
        Log.write("trail: watching")
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(Self.interval))
            }
        }
    }

    /// Forgets everything too.
    func stop() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        reading?.cancel()
        reading = nil
        log.clear()
        versions = [:]
        failed = nil
        Log.write("trail: paused")
    }

    /// The table watcher calls this with the table it already reads. Ignored while stopped.
    func noticeTable(name: String, headers: [String], bundleID: String) {
        guard isRunning else { return }
        let table = ActivitySignal(at: Date(), bundleID: bundleID, what: .table(name: name, headers: headers))
        if log.add(table) { onChange() }
    }

    private static func isSecret(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return secret.contains { id.hasPrefix($0) }
    }

    private func tick() async {
        log.prune(now: Date())
        versions = versions.filter { file, _ in log.recent().contains { $0.file == file } }
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              let bundleID = app.bundleIdentifier, bundleID != Bundle.main.bundleIdentifier,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !Self.isSecret(bundleID), allows(bundleID) else { return }
        let pid = app.processIdentifier
        let front = await Task.detached { Self.front(of: pid) }.value
        guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }

        let now = Date()
        if let front {
            if log.add(ActivitySignal(at: now, bundleID: bundleID, what: .window(title: front.title))) {
                failed = nil
                onChange()
            }
            if let file = front.document.flatMap(OpenedPDF.file(named:)) { notice(file, in: bundleID, at: now) }
        }
    }

    /// Reads a PDF once per version. While it stays in front, only its time is refreshed.
    private func notice(_ file: URL, in bundleID: String, at now: Date) {
        guard reading == nil else { return }
        let known = versions[file]
        let failed = failed
        let text = log.recent(now: now).first { $0.file == file }?.text
        reading = Task { [weak self] in
            let (version, fresh) = await Task.detached(priority: .utility) { () -> (OpenedPDF.Version?, String?) in
                guard let version = OpenedPDF.Version(of: file), version != failed else { return (nil, nil) }
                if version == known, text != nil { return (version, text) }
                return (version, OpenedPDF.text(of: version))
            }.value
            guard let self, !Task.isCancelled else { return }
            self.reading = nil
            guard let version else { return }
            guard let fresh else {
                self.failed = version
                return
            }
            self.versions[file] = version
            if self.log.add(ActivitySignal(at: now, bundleID: bundleID, what: .document(file: file, text: fresh))) {
                self.onChange()
            }
        }
    }

    /// The title and the document of the focused window. nil: the app did not answer in time.
    private nonisolated static func front(of pid: pid_t) -> Front? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        if let focus = value(of: app, kAXFocusedUIElementAttribute), CFGetTypeID(focus) == AXUIElementGetTypeID() {
            let field = unsafeDowncast(focus, to: AXUIElement.self)
            for attribute in [kAXRoleAttribute, kAXSubroleAttribute] {
                let role = (value(of: field, attribute) as? String ?? "").lowercased()
                if role.contains("secure") || role.contains("password") { return nil }
            }
        }
        guard let raw = value(of: app, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let window = unsafeDowncast(raw, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(window, 0.15)
        return Front(title: String((value(of: window, kAXTitleAttribute) as? String ?? "").prefix(300)),
                     document: value(of: window, kAXDocumentAttribute) as? String)
    }

    private nonisolated static func value(of element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success ? raw : nil
    }
}

private extension ActivitySignal {
    var file: URL? { if case .document(let file, _) = what { file } else { nil } }
    var text: String? { if case .document(_, let text) = what { text } else { nil } }
}
