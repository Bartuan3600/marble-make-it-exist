import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Only the real table watcher installs this sink. No document, instruction or
/// audio crosses this boundary. Neither Python helper receives the credentials.
public struct LangfuseTables: Sendable {
    private let request: URLRequest
    private let transport: any HTTPTransport
    private let session = UUID().uuidString.lowercased()

    public static func configured(repo: URL?, env: [String: String] = ProcessInfo.processInfo.environment,
                                  arguments: [String] = CommandLine.arguments) -> Self? {
        guard !arguments.contains(where: { $0.hasPrefix("--demo-") }),
              !disabled(env) else { return nil }
        // Never combine a process key with a different project's host or secret.
        if env["LANGFUSE_PUBLIC_KEY"] != nil || env["LANGFUSE_SECRET_KEY"] != nil {
            return Self(settings: env)
        }
        guard let url = repo?.appendingPathComponent(".env"),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 65536,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        // The repo often runs the Python backend in mock mode. A deliberate
        // --trace-numbers launch can use its keys for real native tables only.
        // An explicitly offline process, a demo or disabled tracing still wins.
        var keys = ["LANGFUSE_PUBLIC_KEY", "LANGFUSE_SECRET_KEY", "LANGFUSE_HOST",
                    "PIP_EXECUTOR", "LANGFUSE_TRACING_ENABLED"]
        if !arguments.contains("--trace-numbers") { keys.append("MOCK_MODE") }
        var settings: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = pair[0].trimmingCharacters(in: .whitespaces)
            guard keys.contains(key), pair.count == 2 else { continue }
            settings[key] = pair[1].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return Self(settings: settings)
    }

    private static func disabled(_ settings: [String: String]) -> Bool {
        let off = ["0", "false", "no", "off"]
        func flag(_ name: String) -> String? {
            settings[name]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return !off.contains(flag("MOCK_MODE") ?? "false") || flag("PIP_EXECUTOR") == "mock" ||
            off.contains(flag("LANGFUSE_TRACING_ENABLED") ?? "true")
    }

    init?(settings: [String: String], transport: (any HTTPTransport)? = nil) {
        guard !Self.disabled(settings),
              let project = settings["LANGFUSE_PUBLIC_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !project.isEmpty,
              let secret = settings["LANGFUSE_SECRET_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty,
              let host = settings["LANGFUSE_HOST"]?.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
              ["https://cloud.langfuse.com", "https://us.cloud.langfuse.com"].contains(host),
              let url = URL(string: host + "/api/public/otel/v1/traces") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("4", forHTTPHeaderField: "x-langfuse-ingestion-version")
        let credentials = Data("\(project):\(secret)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        self.request = request
        self.transport = transport ?? URLSessionTransport(loopback: false)
    }

    public func sink() -> TableDecision.Sink {
        let batch = Batch(client: self)
        return { batch.enqueue($0) }
    }

    // One writer per batch, including Undo after the watcher has moved on.
    // The lock protects only the short queue. The app never waits on the network.
    private final class Batch: @unchecked Sendable {
        private let client: LangfuseTables
        private let lock = NSLock()
        private var pending: [(TableDecision, Date)] = []
        private var sending = false
        init(client: LangfuseTables) { self.client = client }

        func enqueue(_ step: TableDecision) {
            let start = lock.withLock {
                if pending.count == 128 { pending.removeFirst() }
                pending.append((step, Date()))
                if sending { return false }
                sending = true
                return true
            }
            if start { Task.detached(priority: .utility) { await self.send() } }
        }

        private func take() -> [(TableDecision, Date)] {
            lock.withLock {
                if pending.isEmpty { sending = false }
                defer { pending.removeAll(keepingCapacity: true) }
                return pending
            }
        }

        private func send() async {
            // Coalesce a burst of row checks without delaying approval or writing.
            try? await Task.sleep(for: .milliseconds(120))
            while true {
                let steps = take()
                guard !steps.isEmpty else { return }
                await client.send(steps, trace: self)
            }
        }

        // Used exclusively by the single active sender. A correction belongs to
        // its original offer even though the engine issues a new approval ID.
        private var traceID = ""
        private var parent = ""
        private var order = 0

        func span(_ step: TableDecision, at date: Date) throws -> [String: Any] {
            let encoded = try JSONEncoder().encode(step)
            let fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
            let name = fields?.keys.first ?? "decision"
            let id = String(Self.hexID().prefix(16))
            switch step {
            case .offered, .ambiguousColumns, .conflictingHeader: traceID = ""
            default: break
            }
            if traceID.isEmpty {
                traceID = Self.hexID()
                parent = id
                order = 0
            }
            order += 1
            let attributes = [
                "langfuse.trace.name": "Etc. / Table review",
                "langfuse.environment": "etc-native",
                "langfuse.session.id": client.session,
                "langfuse.observation.type": "span",
                "langfuse.observation.output": String(decoding: encoded, as: UTF8.self)
            ]
            let stamp = String(UInt64(date.timeIntervalSince1970 * 1_000_000_000))
            var span: [String: Any] = [
                "traceId": traceID, "spanId": id, "name": String(format: "%02d %@", order, name),
                "kind": 1, "startTimeUnixNano": stamp, "endTimeUnixNano": stamp,
                "attributes": attributes.map { ["key": $0.key, "value": ["stringValue": $0.value]] }
            ]
            if id != parent { span["parentSpanId"] = parent }
            return span
        }

        private static func hexID() -> String {
            UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }
    }

    private func send(_ steps: [(TableDecision, Date)], trace: Batch) async {
        do {
            let spans = try steps.map { try trace.span($0.0, at: $0.1) }
            let resource = ["attributes": [["key": "service.name", "value": ["stringValue": "etc"]]]]
            let scope: [String: Any] = ["scope": ["name": "etc.tables"], "spans": spans]
            let body = ["resourceSpans": [["resource": resource, "scopeSpans": [scope]]]]
            var post = request
            post.httpBody = try JSONSerialization.data(withJSONObject: body)
            let response = try await transport.send(post)
            if (200..<300).contains(response.status) {
                let reply = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any]
                let partial = reply?["partialSuccess"] as? [String: Any]
                if (partial?["rejectedSpans"] as? Int ?? 0) == 0 { return }
            }
        } catch { /* Do not log request data, credentials or error details. */ }
        print("Etc. could not deliver table diagnostics.")
    }
}
