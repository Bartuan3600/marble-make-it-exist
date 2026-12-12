import Foundation
import Security

/// Whether Eti may ask a model when its rules are not enough. Off unless the person turned it on.
///
/// The key goes to one process only: the local API (`serverEnvironment`). The watcher, the permission
/// check and the replay helper never get it. They ask the local API, which holds the limits too
/// (backend/llm/policy.py: which model, how long, what may be sent, what happens without an answer).
public struct ModelAccess: Equatable, Sendable, CustomStringConvertible {
    public static let rulesOnly = ModelAccess(key: nil)
    private let key: String?

    /// nil or an unusable key: rules only.
    public init(key: String?) { self.key = key.flatMap(Self.clean) }

    public var isOn: Bool { key != nil }
    /// Never the key, also not in a log or a crash report.
    public var description: String { isOn ? "OpenAI" : "rules only" }

    public static func clean(_ text: String) -> String? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = key.unicodeScalars.allSatisfy { $0.isASCII && (33...126).contains($0.value) }
        return key.hasPrefix("sk-") && (20...400).contains(key.count) && plain ? key : nil
    }

    /// MOCK_MODE stays true: it also guards the executor and the telemetry export. This only opens the model calls.
    var serverEnvironment: [String: String] {
        guard let key else { return ["PIP_LLM_MODE": "mock"] }
        return ["PIP_LLM_MODE": "cloud", "OPENAI_API_KEY": key,
                "SSL_CERT_FILE": "/etc/ssl/cert.pem"]   // the bundled Python has no certificates of its own
    }

    /// The watcher only learns that reading ahead is worth it.
    var watcherEnvironment: [String: String] { isOn ? ["PIP_READ_AHEAD": "1"] : [:] }
}

/// The OpenAI key in the person's login Keychain. Nothing else in the app stores it.
public enum KeyStore {
    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.pip.native.openai",
         kSecAttrAccount as String: "api-key"]
    }

    /// Asks for the entry, not for the key, so macOS has nothing to confirm.
    public static var exists: Bool { SecItemCopyMatching(item as CFDictionary, nil) == errSecSuccess }

    public static func read() -> String? {
        var query = item
        query[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult public static func save(_ key: String) -> Bool {
        guard let clean = ModelAccess.clean(key) else { return false }
        forget()
        var query = item
        query[kSecValueData as String] = Data(clean.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    public static func forget() { SecItemDelete(item as CFDictionary) }
}

/// How the model calls went so far, in numbers (GET /api/v1/llm/status).
public struct ModelStatus: Equatable, Sendable {
    public var calls: Int
    public var failed: Int
    public var medianMS: Int
    /// "ok", "timeout", "offline", "http_401", ...
    public var last: String

    init?(_ data: Data) {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let jobs = json["calls"] as? [String: [String: Any]] else { return nil }
        func sum(_ name: String) -> Int { jobs.values.compactMap { $0[name] as? Int }.reduce(0, +) }
        calls = sum("calls")
        failed = sum("failed")
        medianMS = jobs["option_choice"]?["median_ms"] as? Int ?? 0
        last = json["last_outcome"] as? String ?? ""
    }

    public var line: String {
        switch last {
        case "": return "No question asked yet."
        case "ok": return medianMS > 0 ? String(format: "OpenAI answers in about %.1f s.", Double(medianMS) / 1000) : "OpenAI answers."
        case "http_401", "http_403": return "OpenAI did not accept this key. Eti uses its rules."
        case "http_429": return "The OpenAI limit or credit is used up. Eti uses its rules."
        default: return "OpenAI is not answering right now. Eti uses its rules."
        }
    }
}

/// A change to the rows under review that a model read out of the person's words.
public struct TableChange: Decodable, Equatable, Sendable {
    public let understood: Bool
    /// IDs of the rows that stay.
    public let keep: [String]
    /// The new day for all of them, as yyyy-mm-dd.
    public let date: String?

    public init(understood: Bool, keep: [String], date: String? = nil) {
        self.understood = understood
        self.keep = keep
        self.date = date
    }
}

public extension LocalAPI {
    func modelStatus() async -> ModelStatus? {
        (try? await get("api/v1/llm/status", timeout: 3)).flatMap(ModelStatus.init)
    }

    /// nil: no model or no answer. The caller then does what it did without one.
    func tableChange(_ said: String, in preview: TablePreview, today: DayDate) async -> TableChange? {
        var request = URLRequest(url: base.appendingPathComponent("api/v1/assist/table"))
        request.httpMethod = "POST"
        request.timeoutInterval = 7
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "said": said, "today": today.iso, "headers": preview.headers,
            "rows": preview.rows.map { ["id": $0.caseID, "values": $0.values] as [String: Any] },
        ] as [String: Any])
        guard let (status, body) = try? await http.send(request), status == 200 else { return nil }
        return try? JSONDecoder().decode(TableChange.self, from: body)
    }
}
