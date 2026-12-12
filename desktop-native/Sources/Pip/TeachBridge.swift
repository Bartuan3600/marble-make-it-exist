import AppKit
import CryptoKit
import Foundation
import Observation
import PipCore

/// One child per request. Live replay and example plans use separate commands.
@MainActor @Observable
final class TeachBridge {
    struct Plan: Decodable {
        let kind: Int
        let rows, items: [[String]]
        let destination, digest: String
        let confidence: BlueprintConfidence
    }

    struct Recording: Decodable, Identifiable {
        struct Input: Decodable, Identifiable { let id, label: String }
        let id, name, digest, fileMode: String
        let trigger: Int
        let steps: [String]
        let inputs: [Input]
        let confidence: BlueprintConfidence?
    }

    struct Saved: Identifiable {
        let id, name: String
    }

    private struct Approval: Decodable {
        let id, title, detail: String
        let point: [CGFloat]?
    }

    /// Show the exact proposed Quartz point without taking focus from the destination.
    private var marker: NSPanel?

    private func showTarget(_ point: [CGFloat]) -> Bool {
        guard point.count == 2, let main = NSScreen.screens.first else { return false }
        let center = NSPoint(x: point[0], y: main.frame.maxY - point[1])
        guard NSScreen.screens.contains(where: { $0.frame.contains(center) }) else { return false }
        let rect = NSRect(x: center.x - 16, y: center.y - 16, width: 32, height: 32)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let ring = NSView(frame: NSRect(origin: .zero, size: rect.size))
        ring.wantsLayer = true
        ring.layer?.cornerRadius = 16
        ring.layer?.borderWidth = 3
        ring.layer?.borderColor = NSColor.systemOrange.cgColor
        panel.contentView = ring
        marker = panel
        panel.orderFrontRegardless()
        return true
    }

    private struct Reply: Decodable {
        var recording: Recording?
        var approval: Approval?
        var progress, summary: String?
        var fixes: Int?
        var session: TeachRecordingSession?
        var saved, error, output: String?
        var plan: Plan?
    }

    private weak var model: TeachEtiModel?
    private let root: URL
    private let repo: () -> URL?
    private let allowed: () -> [String]
    private let allApps: () -> Bool
    let reviewAccess: () -> Void
    private(set) var needsRecordingAccess = false
    private var child: Process?
    private var input: Pipe?
    private var job: Task<Void, Never>?
    private var current: Plan?
    private var selection: [URL] = []
    private var result: (URL, SHA256.Digest)?
    private var portal: TeachPortal?
    private var reminders: TeachReminders?
    var message = ""
    var saved: [Saved] = []
    private(set) var recording: Recording?
    private var selectedID = ""
    var values: [String: String] = [:]
    private var document: URL?
    private var pending: Approval? {
        didSet {
            if pending == nil {
                marker?.orderOut(nil)
                marker = nil
            }
        }
    }
    var reviewingStep: Bool { pending != nil }
    var canReplay: Bool {
        guard let recording, model?.canStart == true, !apps.isEmpty else { return false }
        return recording.inputs.allSatisfy {
            !(values[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func prepare(_ id: String) {
        guard model?.canStart == true, model?.live == true else { return }
        clearRecording()
        selectedID = id
        request("prepare")
    }

    func clearRecording() {
        recording = nil
        needsRecordingAccess = false
        values = [:]
        document = nil
        pending = nil
        selectedID = ""
        message = ""
    }

    func replay() {
        guard let recording, canReplay, model?.live == true else { return }
        if !recording.fileMode.isEmpty {
            let picker = NSOpenPanel()
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = false
            picker.message = recording.fileMode == "table" ?
                "Choose a CSV, TSV or XLSX file. Eti will add the recorded columns to a new copy." :
                "Choose a TXT or Markdown file. Eti will append the values to a new copy."
            guard picker.runModal() == .OK, let url = picker.url else { return }
            document = url
        }
        model?.replayPill("Preparing recorded steps…")
        request("replay")
    }

    private func write<T: Encodable>(_ value: T, to pipe: Pipe) throws {
        var line = try JSONEncoder().encode(value)
        line.append(10)
        try pipe.fileHandleForWriting.write(contentsOf: line)
    }

    func approveStep() {
        guard let pending, let input else { return }
        self.pending = nil
        model?.replayPill("Checking step…")
        do { try write(["approve": pending.id], to: input) }
        catch { fail("The workflow stopped before approval.") }
    }
    var example = 1
    var busy = false
    var matching = false

    func match() {
        guard model?.canStart == true, model?.live == true, !apps.isEmpty else { return }
        selection = []
        clearRecording()
        matching = true
        message = "Repeat the first click or copy in your selected apps within 45 seconds. Review the matched steps on Home."
        request("match")
    }
    var watchesAll: Bool { allApps() && !allowed().isEmpty }
    func resetApps() { selectedApps = nil }
    var visualClicks = false
    private var selectedApps: [String]?
    var apps: [String] {
        let defaults = BackendPlan.uniqueApps(allowed())
        return defaults.isEmpty || watchesAll ? defaults : selectedApps ?? defaults
    }

    var scopeText: String {
        if watchesAll { return "All eligible foreground apps" }
        if apps.isEmpty { return "Choose apps and resume watching" }
        return apps.count > 3 ? "\(apps.count) selected apps" : apps.joined(separator: ", ")
    }

    var appChoices: [String] {
        let running = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard app.activationPolicy == .regular, app.processIdentifier != ProcessInfo.processInfo.processIdentifier
            else { return nil }
            return app.localizedName
        }
        return BackendPlan.uniqueApps(allowed() + apps + running).sorted()
    }

    func selectApp(_ app: String, enabled: Bool) {
        guard !busy, !watchesAll, !allowed().isEmpty else { return }
        var selection = Set(apps)
        if enabled { selection.insert(app) } else { selection.remove(app) }
        selectedApps = selection.sorted()
    }

    init(_ model: TeachEtiModel, root: URL, repo: @escaping () -> URL?,
         reviewAccess: @escaping () -> Void, allApps: @escaping () -> Bool, allowed: @escaping () -> [String]) {
        self.model = model
        self.root = root.appendingPathComponent("Teach", isDirectory: true)
        self.repo = repo
        self.allowed = allowed
        self.allApps = allApps
        self.reviewAccess = reviewAccess
        model.onCommand = { [weak self] in self?.handle($0) }
        loadNames()
    }

    private func loadNames() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        saved = dirs.compactMap { folder -> Saved? in
            let id = folder.lastPathComponent
            guard id.count == 32, id.allSatisfy({ $0.isHexDigit }),
                  let name = try? String(contentsOf: folder.appendingPathComponent("name.txt"), encoding: .utf8)
            else { return nil }
            return Saved(id: id, name: name)
        }.sorted { $0.name < $1.name }
    }

    func choose(_ files: [URL] = []) {
        guard let model, model.live, model.canStart, !model.ownsPill, !busy else { return }
        clearRecording()
        selection = files
        message = "Checking the example files…"
        model.refinements = []
        request("plan")
    }

    private func handle(_ command: TeachEtiModel.Command) {
        switch command {
        case .record:
            clearRecording()
            guard !apps.isEmpty else { message = "Choose apps in Settings and resume watching first."; return }
            let missing = Permissions.recordingAccess().missingForRecording
            guard missing.isEmpty else {
                needsRecordingAccess = true
                message = "To record, allow " + missing.map(\.name).joined(separator: ", ") + "."
                return
            }
            message = "Recording for up to two minutes. Save or cancel to stop."
            var session = TeachRecordingSession.idle
            session.isRecording = true
            session.blueprintName = "My routine"
            model?.apply(session: session)
            request("record")
        case .save(let name):
            guard let input else { return }
            do {
                var data = try JSONEncoder().encode(["save": name])
                data.append(10)
                try input.fileHandleForWriting.write(contentsOf: data)
                try input.fileHandleForWriting.close()
                self.input = nil
            } catch { fail("Recording ended before the routine could be saved.") }
        case .cancel, .dismiss:
            cancel()
        case .accept:
            guard let plan = current, let repo = repo() else { fail("Review the example again."); return }
            model?.apply(review: .checking(summary: "Checking \(plan.destination)"))
            if plan.kind <= 2 {
                request("run")
                return
            }
            busy = true
            job = Task {
                do {
                    if plan.kind == 3 {
                        let form = TeachPortal()
                        portal = form
                        let summary = try await form.run(repo: repo, rows: plan.rows)
                        try Task.checkCancellation()
                        verified(summary)
                    } else {
                        let store = TeachReminders()
                        reminders = store
                        let summary = try await store.run(plan.rows)
                        try Task.checkCancellation()
                        verified(summary)
                    }
                } catch {
                    if !Task.isCancelled { fail(error.localizedDescription) }
                }
            }
        case .undo:
            do {
                if let (url, digest) = result {
                    guard try SHA256.hash(data: Data(contentsOf: url)) == digest else {
                        message = "The copy changed. Undo kept your edits."
                        return
                    }
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
                try reminders?.undo()
                model?.waveOff()
                message = "Undone."
            } catch { message = "Undo stopped. Check the result for later edits." }
        }
    }

    func cancel() {
        clearRecording()
        matching = false
        job?.cancel()
        job = nil
        try? input?.fileHandleForWriting.close() // recorder discards the private temporary session on EOF
        input = nil
        child = nil
        current = nil
        busy = false
        result = nil
        portal?.close()
        portal = nil
        reminders = nil
        message = ""
    }

    private func fail(_ text: String) {
        if let reminders, reminders.hasChanges {
            busy = false
            message = text
            model?.apply(review: .needsUndo(reason: text))
            return
        }
        cancel()
        model?.apply(session: .idle)
        message = text
    }

    private func request(_ action: String) {
        guard let repo = repo() else { fail("Choose the local engine in Settings."); return }
        busy = true
        let process = Process(), stream = Pipe(), commands = Pipe()
        var payload: [String: Any] = ["action": action, "root": root.path, "apps": apps,
                                     "allApps": watchesAll, "visual": visualClicks,
                                     "files": selection.map(\.path), "case": example, "digest": current?.digest ?? ""]
        do {
            if action == "prepare" { payload["id"] = selectedID }
            if action == "replay", let recording {
                payload["id"] = recording.id
                payload["trigger"] = recording.trigger
                payload["digest"] = recording.digest
                payload["document"] = document?.path
            }
            let json = try JSONSerialization.data(withJSONObject: payload)
            process.executableURL = URL(fileURLWithPath: RepoLocator.python(in: Bundle.main.bundleURL))
            process.currentDirectoryURL = repo
            process.arguments = ["-B", "-s", "-u", "-m", "backend.watch.teach_host", String(decoding: json, as: UTF8.self)]
            process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(),
                                   "PYTHONUTF8": "1", "MOCK_MODE": ["record", "match", "replay"].contains(action) ? "false" : "true"]
            process.standardInput = commands
            process.standardOutput = stream
            process.standardError = FileHandle.nullDevice
            try process.run()
        } catch { fail("Could not start the local engine."); return }
        child = process
        input = commands
        if action == "replay" {
            do { try write(["values": values], to: commands) }
            catch { fail("Could not send this run’s inputs."); return }
        }
        // Keep draining even after Cancel, so the recorder can finish deleting its temporary files.
        Task {
            do {
                for try await line in stream.fileHandleForReading.bytes.lines {
                    guard child === process else { continue }
                    let reply = try JSONDecoder().decode(Reply.self, from: Data(line.utf8))
                    if let approval = reply.approval {
                        if let point = approval.point, !showTarget(point) {
                            fail("The target is outside the visible displays.")
                            continue
                        }
                        pending = approval
                        message = approval.title + " · " + approval.detail
                        model?.replayPill(approval.title, detail: approval.detail)
                        continue
                    }
                    if let progress = reply.progress {
                        message = progress
                        model?.replayPill(progress)
                        continue
                    }
                    if var session = reply.session {
                        session.blueprintName = model?.session.blueprintName ?? ""
                        model?.apply(session: session)
                        continue
                    }
                    child = nil
                    input = nil
                    busy = false
                    matching = false
                    if let error = reply.error { fail(error) }
                    else if let next = reply.recording {
                        recording = next
                        values = [:]
                        message = next.inputs.isEmpty ? "Review the recorded actions below." : "Enter fresh values below. Shared inputs are reused across steps."
                        if let confidence = next.confidence {
                            message = confidence.badge + " · " + confidence.matchedSignals.joined(separator: " · ")
                            model?.notifyMatch(next.name)
                        }
                    } else if let summary = reply.summary, reply.output == nil {
                        clearRecording()
                        let fixes = reply.fixes ?? 0
                        message = summary + (fixes > 0 ? " · \(fixes) corrections" : "")
                        model?.replayPill(message, finished: true)
                    } else if let name = reply.saved {
                        loadNames()
                        model?.apply(session: .idle)
                        message = "Saved \(name) on this Mac."
                    } else if let plan = reply.plan {
                        offer(plan)
                    } else if let path = reply.output {
                        let url = URL(fileURLWithPath: path)
                        guard let data = try? Data(contentsOf: url) else { fail("Could not read the verified copy."); return }
                        result = (url, SHA256.hash(data: data))
                        if let summary = reply.summary {
                            clearRecording()
                            verified(summary)
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                            continue
                        }
                        let count = current?.rows.count ?? 0
                        verified(current?.kind == 1 ? "\(count) rows checked" : "\(count * 5) fields checked")
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else { fail("Unexpected reply from the local engine.") }
                }
            } catch {
                if child === process { fail("Could not read the local result.") }
            }
            if child === process { fail("The local engine stopped. Check the packaged Python runtime.") }
        }
    }

    private func offer(_ plan: Plan) {
        guard let model, model.canStart, !model.ownsPill else { message = "Finish the other offer first."; return }
        current = plan
        example = plan.kind
        let items = plan.items.enumerated().map {
            RoutineLook.Item(id: String($0.offset), label: $0.element[0], detail: $0.element[1])
        }
        let note = plan.kind <= 2 ? "New copy including the example. Originals stay intact." :
            (plan.kind == 3 ? "Submit four examples in a private local form." : "Only the Etc Demo list. Confirm conflicts separately.")
        let routine = RoutineLook(destination: plan.destination, destinationDetail: note, items: items,
                                  remainingCount: 0, learnedFrom: plan.confidence.matchedSignals, verifiedRunCount: nil,
                                  verifiedCount: 0, elapsedMS: nil)
        message = note
        model.apply(confidence: plan.confidence, routine: routine)
    }

    private func verified(_ summary: String) {
        busy = false
        message = summary
        if var routine = model?.routine {
            for i in routine.items.indices { routine.items[i].state = .verified }
            routine.verifiedCount = routine.items.count
            model?.routine = routine
        }
        model?.apply(review: .verified(summary: summary, healedCount: 0))
    }
}
