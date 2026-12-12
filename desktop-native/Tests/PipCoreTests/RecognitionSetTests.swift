import XCTest
@testable import PipCore

/// Made-up documents with the answer Eti should give, so that a change of the rules shows its cost.
/// `seen.txt`: the rules were tuned after reading these. `fresh.txt`: written before that tuning and
/// run once after it. That run took "How to check a commission statement" for a statement; this was then fixed.
/// PIP_SHOW_RECOGNITION=1 prints every answer.
final class RecognitionSetTests: XCTestCase {
    private struct Count: Equatable, CustomStringConvertible {
        /// Known documents: the right kind, "is it this kind?", nothing.
        var right = 0, asked = 0, missed = 0
        /// Papers of another kind: nothing said, or a needless question.
        var quiet = 0, needless = 0
        /// The wrong kind, in both groups. Must stay empty.
        var wrong: [String] = []
        var description: String {
            "right \(right), asked \(asked), missed \(missed), quiet \(quiet), needless \(needless), wrong \(wrong)"
        }
    }

    private func count(_ name: String) throws -> Count {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures/recognition/\(name)")
        var out = Count()
        let now = Date()
        for part in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "@@ ").dropFirst() {
            let lines = part.components(separatedBy: "\n")
            let head = lines[0].components(separatedBy: " | ")
            let text = lines.dropFirst().joined(separator: "\n")
            let seen = ProcessMatcher.recognise([
                ActivitySignal(at: now, bundleID: "", what: .document(file: URL(fileURLWithPath: "/tmp/scan.pdf"), text: text)),
            ], now: now)
            let known = head[1] != "none"
            switch seen {
            case .nothing: if known { out.missed += 1 } else { out.quiet += 1 }
            case .unsure(let all):
                if !known { out.needless += 1 } else if all.map(\.id).contains(head[1]) { out.asked += 1 }
                else { out.wrong.append(head[0]) }
            case .known(let match):
                if match.process.id == head[1] { out.right += 1 } else { out.wrong.append(head[0]) }
            }
            if ProcessInfo.processInfo.environment["PIP_SHOW_RECOGNITION"] != nil { print("\(head[0]): \(seen.short)") }
        }
        print("recognition \(name): \(out)")
        return out
    }

    /// Better numbers are welcome: write them down here. A wrong kind or a needless question is not.
    func testSeen() throws {
        XCTAssertEqual(try count("seen.txt"), Count(right: 32, asked: 10, missed: 20, quiet: 22))
    }

    func testFresh() throws {
        XCTAssertEqual(try count("fresh.txt"), Count(right: 10, quiet: 6))
    }
}

private extension Recognition {
    var short: String {
        switch self {
        case .nothing: "-"
        case .unsure(let all): "unsure \(all.map(\.id).joined(separator: ", "))"
        case .known(let match): "\(match.process.id) (\(match.reasons.last ?? ""))"
        }
    }
}
