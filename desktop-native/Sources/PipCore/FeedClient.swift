import Foundation

/// Loopback HTTP, injectable so tests need no network.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (status: Int, body: Data)
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]   // loopback only, never through a proxy
        config.timeoutIntervalForRequest = 40
        config.urlCredentialStorage = nil
        session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    public func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let (data, response) = try await session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
}

/// Adds this launch's token: without it the local API and the feed refuse every question but "are you up?".
struct TokenTransport: HTTPTransport {
    let token: String
    let http: HTTPTransport

    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        var signed = request
        signed.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return try await http.send(signed)
    }
}

public enum FeedAction: String, Sendable {
    case accept, dismiss
}

/// Client for the watcher's loopback feed: `GET /v1/offer` (long-poll) and `POST /v1/act`.
public struct FeedClient: Sendable {
    public let base: URL
    private let http: HTTPTransport

    public init(port: Int, token: String? = nil, http: HTTPTransport = URLSessionTransport()) {
        self.base = URL(string: "http://127.0.0.1:\(port)")!
        self.http = token.map { TokenTransport(token: $0, http: http) } ?? http
    }

    /// `GET /v1/offer?after=<rev>&wait=<s>&session=<s>`. Throws when the feed is unreachable
    /// or its reply is not a feed snapshot.
    public func poll(after revision: Int, wait: Int = 25, session: String) async throws -> FeedSnapshot {
        var parts = URLComponents(url: base.appendingPathComponent("v1/offer"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "after", value: String(revision)),
            URLQueryItem(name: "wait", value: String(wait)),
            URLQueryItem(name: "session", value: session),
        ]
        var request = URLRequest(url: parts.url!)
        request.timeoutInterval = TimeInterval(wait + 10)
        let (status, body) = try await http.send(request)
        guard status == 200 else { throw URLError(.badServerResponse) }
        return try FeedSnapshot.decode(body)
    }

    /// Correction receipts are deliberately distinct from approval receipts.
    func steer(_ note: String?, id: String, revision: Int) async -> SteeringReply {
        struct Response: Decodable {
            let mode: String
            let offer_id: String
            let revision: Int?
            let forwarded: Bool?
        }
        let action = note == nil ? "dismiss" : "note"
        var body: [String: Any] = ["action": action, "offer_id": id, "revision": revision]
        body["user_note"] = note
        var request = URLRequest(url: base.appendingPathComponent("v1/act"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (status, data) = try await http.send(request)
            if status == 409 { return .stale }
            let result = try JSONDecoder().decode(Response.self, from: data)
            guard result.offer_id == id else { return .unavailable }
            if note == nil, status == 200, result.mode == "dismissed" { return .stopped }
            if note != nil, status == 202, result.mode == "pending", result.revision == revision,
               result.forwarded != true { return .pending }
        } catch { return .unavailable }
        return .unavailable
    }

    /// `POST /v1/act` with the exact offer id and the revision it was published at.
    /// Never throws: a failed or unreadable answer is `.unknown`, which callers treat as "not confirmed".
    public func act(_ action: FeedAction, offerID: String, revision: Int) async -> FeedAnswer {
        var request = URLRequest(url: base.appendingPathComponent("v1/act"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10   // the watcher forwards to the API with a 5 s timeout first
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = ["action": action.rawValue, "offer_id": offerID, "revision": revision]
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        do {
            let (status, body) = try await http.send(request)
            let result = FeedAnswer.from(status: status, body: body)
            if case .accepted(let echoed, _, _) = result, action != .accept || echoed != offerID {
                return .unknown("unexpected reply")
            }
            return result
        } catch {
            return .unknown((error as? URLError)?.code == .timedOut ? "timeout" : "no connection")
        }
    }
}

/// Follows the feed exactly as the README's `followPip` does: long-poll with the last revision
/// and session; on an error or a closed feed paint nothing, forget the session, wait, retry.
public final class FeedFollower: @unchecked Sendable {
    private let client: FeedClient
    private let retryDelay: Duration
    private var task: Task<Void, Never>?

    public init(client: FeedClient, retryDelay: Duration = .seconds(2)) {
        self.client = client
        self.retryDelay = retryDelay
    }

    /// `paint(nil)` means: no usable feed right now (down, closed or restarting).
    public func start(paint: @escaping @Sendable (FeedSnapshot?) async -> Void) {
        stop()
        let client = self.client
        let delay = self.retryDelay
        task = Task {
            var session = ""
            var revision = -1
            while !Task.isCancelled {
                let snapshot = try? await client.poll(after: revision, wait: 25, session: session)
                if Task.isCancelled { break }
                guard let snapshot, !snapshot.closed else {
                    await paint(nil)
                    session = ""
                    revision = -1
                    try? await Task.sleep(for: delay)
                    continue
                }
                session = snapshot.session
                revision = snapshot.revision
                await paint(snapshot)
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }
}

// MARK: - Local API (read-only tabs)

public struct RoutineCard: Decodable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var version: Int
    public var status: String
    public var trust: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? id
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 0
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        trust = try c.decodeIfPresent(String.self, forKey: .trust) ?? ""
    }
    enum CodingKeys: String, CodingKey { case id, title, version, status, trust }

    /// Plain words for the brain's trust value. Unknown values are shown as they are.
    public var trustLabel: String {
        switch trust {
        case "ask_first": return "Asks first"
        case "auto_when_sure": return "On its own when sure"
        default: return trust.replacingOccurrences(of: "_", with: " ")
        }
    }
}

public struct LearnedItem: Decodable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var routineID: String
    public var learnedFrom: String
    public var status: String

    enum CodingKeys: String, CodingKey {
        case id, name, routineID = "routine_id", learnedFrom = "learned_from", status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        routineID = try c.decodeIfPresent(String.self, forKey: .routineID) ?? ""
        learnedFrom = try c.decodeIfPresent(String.self, forKey: .learnedFrom) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
    }
}

/// The local brain's JSON API (backend/api/server.py): the lists the window shows, and the
/// person's answer about something the brain noticed in mail.
public struct LocalAPI: Sendable {
    public let base: URL
    let http: HTTPTransport
    private let token: String?

    public init(port: Int, token: String? = nil, http: HTTPTransport = URLSessionTransport()) {
        self.base = URL(string: "http://127.0.0.1:\(port)")!
        self.token = token
        self.http = token.map { TokenTransport(token: $0, http: http) } ?? http
    }

    /// What the replay helper needs to ask this API. Goes through its private pipe, never an argument.
    public var helperAccess: [String: String] { ["url": base.absoluteString, "token": token ?? ""] }

    func get(_ path: String, timeout: TimeInterval = 5) async throws -> Data {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.timeoutInterval = timeout
        let (status, body) = try await http.send(request)
        guard status == 200 else { throw URLError(.badServerResponse) }
        return body
    }

    public func healthy() async -> Bool {
        guard let data = try? await get("api/v1/health", timeout: 2),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return json["status"] as? String == "ok"
    }

    /// True only when the server itself says it runs in mock mode (local decisions only).
    public func mockMode() async -> Bool? {
        guard let data = try? await get("api/v1/health", timeout: 2),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return json["mock_mode"] as? Bool
    }

    public func routines() async throws -> [RoutineCard] {
        try JSONDecoder().decode([RoutineCard].self, from: try await get("api/v1/routines"))
    }

    public func learned() async throws -> [LearnedItem] {
        try JSONDecoder().decode([LearnedItem].self, from: try await get("api/v1/learned"))
    }

    /// "Yes" to a pending lesson, or "Forget" for any lesson. false: the brain did not take it.
    public func answer(learned id: String, keep: Bool) async -> Bool {
        var request = URLRequest(url: base.appendingPathComponent("api/v1/outcome"))
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode([
            "session_id": "etc-window", "case_id": "window", "learned_id": id,
            "kind": keep ? "confirm_learning" : "undo_learning",
        ])
        guard let (status, _) = try? await http.send(request) else { return false }
        return status == 200
    }
}
