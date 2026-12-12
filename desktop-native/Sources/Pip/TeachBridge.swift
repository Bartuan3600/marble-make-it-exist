import AppKit
import CryptoKit
import Foundation
import Observation
import PipCore

/// One child per request. Recording is the only operation allowed to enable Mac capture.
@MainActor @Observable
final class TeachBridge {
    struct Plan: Decodable {
        let kind: Int
        let rows, items: [[String]]
        let destination, digest: String
        let confidence: BlueprintConfidence
    }

    private struct Reply: Decodable {
        var session: TeachRecordingSession?
        var saved, error, output: String?
        var plan: Plan?
    }

    private weak var model: TeachEtiModel?
    private let root: URL
    private let repo: () -> URL?
    private let allowed: () -> [String]
    private var child: Process?
    private var input: Pipe?
    private var job: Task<Void, Never>?
    private var current: Plan?
    private var selection: [URL] = []
    private var result: (URL, SHA256.Digest)?
    private var portal: TeachPortal?
    private var reminders: TeachReminders?
    var message = ""
    var names: [String] = []
    var example = 1
    var busy = false
    var matching = false

    func match() {
        guard model?.canStart == true, model?.live == true, !apps.isEmpty else { return }
        selection = []
        matching = true
        message = "Repeat the first click or copy in your selected apps within 45 seconds. Only example files will run."
        request("match")
    }
    var apps: [String] { allowed() }

    init(_ model: TeachEtiModel, root: URL, repo: @escaping () -> URL?, allowed: @escaping () -> [String]) {
        self.model = model
        self.root = root.appendingPathComponent("Teach", isDirectory: true)
        self.repo = repo
        self.allowed = allowed
        model.onCommand = { [weak self] in self?.handle($0) }
        loadNames()
    }

    private func loadNames() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        names = dirs.compactMap { try? String(contentsOf: $0.appendingPathComponent("name.txt"), encoding: .utf8) }.sorted()
    }

    func choose(_ files: [URL] = []) {
        guard let model, model.live, model.canStart, !model.ownsPill, !busy else { return }
        selection = files
        message = "Checking the example files…"
        model.refinements = []
        request("plan")
    }

    private func handle(_ command: TeachEtiModel.Command) {
        switch command {
        case .record:
            guard !apps.isEmpty else { message = "Choose apps in Settings and resume watching first."; return }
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
        let payload: [String: Any] = ["action": action, "root": root.path, "apps": apps,
                                     "files": selection.map(\.path), "case": example, "digest": current?.digest ?? ""]
        do {
            let json = try JSONSerialization.data(withJSONObject: payload)
            process.executableURL = URL(fileURLWithPath: RepoLocator.python(in: Bundle.main.bundleURL))
            process.currentDirectoryURL = repo
            process.arguments = ["-B", "-s", "-u", "-m", "backend.watch.teach_host", String(decoding: json, as: UTF8.self)]
            process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(),
                                   "PYTHONUTF8": "1", "MOCK_MODE": ["record", "match"].contains(action) ? "false" : "true"]
            process.standardInput = commands
            process.standardOutput = stream
            process.standardError = FileHandle.nullDevice
            try process.run()
        } catch { fail("Could not start the local engine."); return }
        child = process
        input = commands
        // Keep draining even after Cancel, so the recorder can finish deleting its temporary files.
        Task {
            do {
                for try await line in stream.fileHandleForReading.bytes.lines {
                    guard child === process else { continue }
                    let reply = try JSONDecoder().decode(Reply.self, from: Data(line.utf8))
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
                    else if let name = reply.saved {
                        loadNames()
                        model?.apply(session: .idle)
                        message = "Saved \(name) on this Mac."
                    } else if let plan = reply.plan {
                        offer(plan)
                    } else if let path = reply.output {
                        let url = URL(fileURLWithPath: path)
                        guard let data = try? Data(contentsOf: url) else { fail("Could not read the verified copy."); return }
                        result = (url, SHA256.hash(data: data))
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
