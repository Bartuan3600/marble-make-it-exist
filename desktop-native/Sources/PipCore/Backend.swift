import Darwin
import Foundation

/// Where Pip keeps its data: ~/Library/Application Support/Pip (folder 0700, files 0600).
public struct AppPaths: Sendable {
    public let root: URL

    public init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pip", isDirectory: true)
    }

    public var receipts: URL { root.appendingPathComponent("receipts.json") }
    public var tableRuns: URL { root.appendingPathComponent("table-runs.json") }
    public var rules: URL { root.appendingPathComponent("rules.json") }
    public var ownRules: URL { root.appendingPathComponent("own-rules.json") }
    public var learnedRoutines: URL { root.appendingPathComponent("learned-routines.json") }
    public var diary: URL { root.appendingPathComponent("diary.sqlite") }
    public var learned: URL { root.appendingPathComponent("learned.json") }
    public var logs: URL { root.appendingPathComponent("logs", isDirectory: true) }
    public var pids: URL { root.appendingPathComponent("backend.pids") }

    /// Creates the folders, private to this user. Existing files are tightened to 0600.
    public func prepare() throws {
        let fm = FileManager.default
        for dir in [root, logs] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        for file in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where !file.hasDirectoryPath {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }
}

public enum RepoLocator {
    public static let envKey = "PIP_REPO_ROOT"
    public static let defaultsKey = "repoRoot"

    /// A folder is the repo root when it holds the API server and the watcher.
    public static func isRepoRoot(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent("backend/api/server.py").path)
            && fm.fileExists(atPath: url.appendingPathComponent("backend/watch/__main__.py").path)
    }

    /// The engine build.sh puts inside the app: Contents/Resources/engine.
    public static func bundled(in bundle: URL) -> URL? {
        let url = bundle.appendingPathComponent("Contents/Resources/engine", isDirectory: true)
        return isRepoRoot(url) ? url.standardizedFileURL : nil
    }

    /// The app's own Python when it ships one, else the one from Apple's developer tools.
    public static func python(in bundle: URL) -> String {
        let own = bundle.appendingPathComponent("Contents/Resources/python/bin/python3").path
        return FileManager.default.isExecutableFile(atPath: own) ? own : "/usr/bin/python3"
    }

    /// Order: the env var PIP_REPO_ROOT, the path stored in UserDefaults ("repoRoot"), the engine
    /// inside the app, then every folder above the app bundle (a build without its own engine).
    public static func find(env: [String: String], stored: String?, bundle: URL) -> URL? {
        for path in [env[envKey], stored].compactMap({ $0 }) where !path.isEmpty {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            if isRepoRoot(url) { return url.standardizedFileURL }
        }
        if let own = bundled(in: bundle) { return own }
        var url = bundle.standardizedFileURL
        for _ in 0..<12 {
            url = url.deletingLastPathComponent()
            if isRepoRoot(url) { return url }
            if url.path == "/" { break }
        }
        return nil
    }
}

public enum PortPicker {
    /// True when nothing listens on 127.0.0.1:port (checked by binding it for a moment).
    public static func isFree(_ port: Int) -> Bool {
        bind(port: port) != nil
    }

    /// The preferred port if it is free, else any free port the system hands out.
    public static func pick(preferred: Int, avoiding taken: Set<Int> = []) -> Int? {
        if preferred > 0, !taken.contains(preferred), isFree(preferred) { return preferred }
        for _ in 0..<8 {
            if let port = bind(port: 0), !taken.contains(port) { return port }
        }
        return nil
    }

    /// Binds 127.0.0.1:port, reads the port back, closes the socket again. nil: taken.
    private static func bind(port: Int) -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var yes: Int32 = 1   // like Python's HTTPServer: a just-closed port counts as free
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, size) }
        }
        guard bound == 0 else { return nil }
        var out = sockaddr_in()
        var len = size
        let named = withUnsafeMutablePointer(to: &out) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        return named == 0 ? Int(in_port_t(bigEndian: out.sin_port)) : nil
    }
}

/// The two child processes and their environment. Pure, so the rules are testable:
/// local decisions only, no keys, no .env, data in Application Support.
public struct BackendPlan: Equatable, Sendable {
    public static let defaultAPIPort = 8000
    public static let defaultFeedPort = 8765
    public static let defaultApps = "Mail,Preview,Vorschau,Numbers,Microsoft Excel,Microsoft Word,Pages,Safari,Google Chrome,TextEdit"
    public var watchAllApps = false

    public var python: String
    public var repo: URL
    public var apiPort: Int
    public var feedPort: Int
    public var apps: String
    public var paths: URL
    /// PIP_TODAY (e.g. 2026-12-07): fixes the scenario date for scripted checks. nil: the real date.
    public var today: String?

    public init(python: String = "/usr/bin/python3", repo: URL, apiPort: Int, feedPort: Int, apps: String,
                paths: AppPaths, today: String? = nil) {
        self.python = python
        self.repo = repo
        self.apiPort = apiPort
        self.feedPort = feedPort
        self.apps = apps
        self.paths = paths.root
        self.today = today
    }

    /// One switch per app, even when both names of Preview appear in Settings.
    public static func uniqueApps(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { name in
            let key = name.lowercased()
            return seen.insert(key == "vorschau" ? "preview" : key).inserted
        }
    }

    /// Only "YYYY-MM-DD" is passed on; anything else is dropped.
    public static func cleanToday(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), DayDate(iso: raw) != nil else { return nil }
        return raw
    }

    /// "Mail, Safari" -> "Mail,Safari". Names only: letters, digits, spaces, dots, dashes.
    public static func cleanApps(_ raw: String) -> String {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.count <= 60 && $0.allSatisfy { $0.isLetter || $0.isNumber || " .-_".contains($0) } }
            .joined(separator: ",")
    }

    /// A fresh, small environment. Nothing is inherited, so no API key of the user can reach the
    /// children, and MOCK_MODE=true keeps every decision on this Mac.
    public var environment: [String: String] {
        let store = AppPaths(root: paths)
        var env = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(),
            "LANG": "en_US.UTF-8",
            "TMPDIR": NSTemporaryDirectory(),
            "PYTHONPATH": repo.path,
            "PYTHONUNBUFFERED": "1",
            "PYTHONNOUSERSITE": "1",   // do not load packages or startup hooks from the user's Python
            "PYTHONDONTWRITEBYTECODE": "1",   // leave no files in the repo
            "MOCK_MODE": "true",
            "API_PORT": String(apiPort),
            "PORT_OFFSET": "0",
            "PIP_DIARY_PATH": store.diary.path,
            "PIP_LEARNED_PATH": store.learned.path,
        ]
        if let today { env["PIP_TODAY"] = today }
        return env
    }

    /// Only the API (backend/api/server.py `__main__`): 127.0.0.1:API_PORT, no practice desk, no .env.
    public var serverArguments: [String] { ["-m", "backend.api.server"] }

    /// Text only (`--no-screenshots`: no Screen Recording prompt), feed on loopback, our API.
    public var watcherArguments: [String] {
        ["-m", "backend.watch", "--on", "--apps", apps, "--no-screenshots",
         "--feed-port", String(feedPort), "--api", "http://127.0.0.1:\(apiPort)"] + (watchAllApps ? ["--all-apps"] : [])
    }

    public var checkArguments: [String] { ["-m", "backend.watch", "--check"] }
}

/// What `python3 -m backend.watch --check` printed (backend/watch/macos.py check_report).
public struct PermissionCheck: Equatable, Sendable {
    public var accessibility: Bool?      // nil: the line was missing, so Pip does not know
    public var responsibleApp: String

    public init(accessibility: Bool?, responsibleApp: String) {
        self.accessibility = accessibility
        self.responsibleApp = responsibleApp
    }

    public static func parse(_ output: String) -> PermissionCheck {
        var check = PermissionCheck(accessibility: nil, responsibleApp: "")
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Accessibility:") {
                let value = line.dropFirst("Accessibility:".count).trimmingCharacters(in: .whitespaces)
                check.accessibility = value == "usable" ? true : (value == "NOT usable" ? false : nil)
            } else if line.hasPrefix("Responsible app"), let colon = line.range(of: "): ") {
                check.responsibleApp = String(line[colon.upperBound...])
            }
        }
        return check
    }
}
