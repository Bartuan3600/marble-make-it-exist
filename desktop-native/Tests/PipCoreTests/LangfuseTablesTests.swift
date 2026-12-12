import XCTest
@testable import PipCore

final class LangfuseTablesTests: XCTestCase {
    private let keys = ["LANGFUSE_HOST": "https://cloud.langfuse.com",
                        "LANGFUSE_PUBLIC_KEY": "fictional-project", "LANGFUSE_SECRET_KEY": "fictional-secret"]

    private actor Capture: HTTPTransport {
        var requests: [URLRequest] = []

        func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
            requests.append(request)
            return (200, Data("{}".utf8))
        }

        func waitForSpans(_ count: Int) async throws -> [[String: Any]] {
            let end = ContinuousClock.now.advanced(by: .seconds(3))
            while ContinuousClock.now < end {
                var spans: [[String: Any]] = []
                for item in requests {
                    let body = try JSONSerialization.jsonObject(with: XCTUnwrap(item.httpBody)) as? [String: Any]
                    let resources = try XCTUnwrap(body?["resourceSpans"] as? [[String: Any]])
                    let scopes = try XCTUnwrap(resources.first?["scopeSpans"] as? [[String: Any]])
                    spans += try XCTUnwrap(scopes.first?["spans"] as? [[String: Any]])
                }
                if spans.count >= count { return spans }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CocoaError(.fileReadUnknown)
        }
    }

    func testCredentialsStayTogetherAndMockRunsStayLocal() throws {
        for key in keys.keys {
            var partial = keys
            partial[key] = nil
            XCTAssertNil(LangfuseTables.configured(repo: nil, env: partial))
        }
        for (key, value) in [("MOCK_MODE", "true"), ("LANGFUSE_TRACING_ENABLED", "false"),
                             ("PIP_EXECUTOR", "mock"), ("LANGFUSE_HOST", "https://cloud.langfuse.com.invalid"),
                             ("LANGFUSE_HOST", "http://cloud.langfuse.com")] {
            var env = keys
            env[key] = value
            XCTAssertNil(LangfuseTables.configured(repo: nil, env: env))
        }
        XCTAssertNil(LangfuseTables.configured(repo: nil, env: keys, arguments: ["--demo-table"]))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(".env")
        let fixture = keys.map { "\($0)=\"\($1)\"" }.joined(separator: "\n")
        try fixture.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNotNil(LangfuseTables.configured(repo: dir, env: [:], arguments: []))
        XCTAssertNil(LangfuseTables.configured(repo: dir, env: ["LANGFUSE_SECRET_KEY": "other"]))
        XCTAssertNil(LangfuseTables.configured(repo: dir, env: ["LANGFUSE_TRACING_ENABLED": "0"]))
        try (fixture + "\nMOCK_MODE=true").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(LangfuseTables.configured(repo: dir, env: [:]))
        let tracing = ["--trace-numbers"]
        XCTAssertNotNil(LangfuseTables.configured(repo: dir, env: [:], arguments: tracing))
        XCTAssertNil(LangfuseTables.configured(repo: dir, env: [:], arguments: tracing + ["--demo-table"]))
        XCTAssertNil(LangfuseTables.configured(repo: dir, env: ["MOCK_MODE": "true"], arguments: tracing))
        try (fixture + "\nLANGFUSE_TRACING_ENABLED=false").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(LangfuseTables.configured(repo: dir, env: [:], arguments: tracing))
    }

    func testCorrectionAndLateUndoStayWithTheOriginalOffer() async throws {
        let http = Capture()
        let trace = try XCTUnwrap(LangfuseTables(settings: keys, transport: http))
        let first = trace.sink()
        first(.offered(examples: 1, sourceColumns: [2, 1], rows: 2))
        first(.revised(removedRows: 1, changedColumns: [], rows: 1))
        first(.approved(rows: 1))
        first(.verified(row: 1))
        first(.finished(verified: 1))
        let offered = try await http.waitForSpans(5)
        let parent = try XCTUnwrap(offered.first?["spanId"] as? String)
        trace.sink()(.ambiguousColumns)
        first(.undone(rows: 1))
        let all = try await http.waitForSpans(7)
        let roots = all.filter { $0["parentSpanId"] == nil }
        XCTAssertEqual(roots.count, 2)
        XCTAssertEqual(Set(roots.compactMap { $0["traceId"] as? String }).count, 2)
        let children = all.filter { $0["parentSpanId"] as? String == parent }
        XCTAssertEqual(children.compactMap { $0["name"] as? String },
                       ["02 revised", "03 approved", "04 verified", "05 finished", "06 undone"])
        let requests = await http.requests
        for request in requests {
            XCTAssertEqual(request.url?.absoluteString, "https://cloud.langfuse.com/api/public/otel/v1/traces")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
            let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
            XCTAssertTrue(body.contains("etc-native"))
            XCTAssertFalse(body.contains("fictional-"))
        }
    }
}
