import Foundation

/// One API process and its watcher share a short-lived secret. Never store it with a receipt.
struct NativeReminderAPI: Sendable {
    private let endpoint: URL
    private let token: String
    private let http: HTTPTransport

    init?(port: Int, http: HTTPTransport = URLSessionTransport()) {
        guard (1...65535).contains(port),
              let url = URL(string: "http://127.0.0.1:\(port)/_native/reminder") else { return nil }
        endpoint = url
        token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        self.http = http
    }

    func environment(for plan: BackendPlan) -> [String: String] {
        var env = plan.environment
        env["PIP_REMINDER_TOKEN"] = token
        return env
    }

    private func request(_ body: Data) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 2
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.httpBody = body
        return request
    }

    /// #122 rejects a deliberately empty event only after authenticating the native route.
    /// Older feedback-only servers return 404. No proposal is reserved by this probe.
    func ready() async -> Bool {
        guard let (status, body) = try? await http.send(request(Data("{}".utf8))), status == 400,
              let reply = try? JSONDecoder().decode([String: Bool].self, from: body) else { return false }
        return reply == ["ok": false]
    }

    enum Kind: String, Codable, Sendable {
        case finished, undone, notSaved = "not_saved"
    }

    private struct Reply: Decodable {
        let ok: Bool
        let kind: Kind
        let verified_count: Int
    }

    /// Send only the binding and read-back facts. The feed revision in the response to a
    /// click is a different counter. The receipt always carries the original offer revision.
    func send(_ kind: Kind, receipt: Receipt) async -> Bool {
        guard !receipt.demo, receipt.forwarded, receipt.kind == "reminder",
              let revision = receipt.offerRevision, revision > 0 else { return false }
        var event: [String: Any] = [
            "kind": kind.rawValue, "offer_id": receipt.offerID, "revision": revision,
            "proposal_id": receipt.proposalID, "case_id": receipt.caseID
        ]
        if kind != .notSaved {
            guard let id = receipt.itemID, !id.isEmpty, let due = receipt.saved["due"],
                  DayDate(iso: due) != nil else { return false }
            event["item_id"] = id
            event["due_date"] = due
            event["verified"] = true
            if kind == .finished { event["elapsed_ms"] = receipt.elapsedMS }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: event) else { return false }
        let post = request(data)
        // The diary accepts the same receipt more than once. Never retry a save or a delete.
        for _ in 0..<2 {
            guard let (status, body) = try? await http.send(post), status < 500 else { continue }
            guard status == 200, let reply = try? JSONDecoder().decode(Reply.self, from: body) else { return false }
            return reply.ok && reply.kind == kind && reply.verified_count >= 0
        }
        return false
    }
}
