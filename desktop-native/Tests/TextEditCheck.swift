// Standalone native check. Creates a fresh, fictional document on each run.
// Never requests an Accessibility permission or opens an existing user's file.
import AppKit
import ApplicationServices

@main
struct TextEditCheck {
    enum Failure: Error { case noPermission, notFocused, preview, write, undo }

    @MainActor static func main() async {
        do {
            guard CommandLine.arguments == [CommandLine.arguments[0], "--rehearse-fictional-list"] else {
                print("Pass --rehearse-fictional-list to open one temporary TextEdit file.")
                exit(2)
            }
            guard AXIsProcessTrusted() else { throw Failure.noPermission }
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("Eti-Check-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let file = directory.appendingPathComponent("Check-in.txt")
            let data = "ID\tName\tRoom\nR1\tÉva\tOak\nR2\tImani\tAsh\nR3\tNoa\tElm\n\nRef\tPlace\tHost\nR1\tOak\tÉva\n"
            try data.write(to: file, atomically: true, encoding: .utf8)
            let app = URL(fileURLWithPath: "/System/Applications/TextEdit.app", isDirectory: true)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: config)
            for _ in 0..<50 {
                if TextEditList.isFocused(file: file.resolvingSymlinksInPath()) { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let list = try? TextEditList(focusedFile: file) else { throw Failure.notFocused }
            let source = try list.source.read()
            let original = try list.read()
            let blank = ["", "", ""]
            let expected = [["R2", "Ash", "Imani"], ["R3", "Elm", "Noa"]]
            guard original.rows == [["R1", "Oak", "Éva"], blank, blank] else { throw Failure.preview }
            let batch = TableBatch(table: list, source: list.source, key: list.key, today: { "test" })
            guard let offer = await batch.prepare(), offer.preview.rows.map(\.values) == expected,
                  try list.read() == original else { throw Failure.preview }
            print("Two rows proposed. Document unchanged before test approval.")
            guard let saved = await batch.approve(offer.id), saved.preview.verifiedCount == 2,
                  try list.read().rows == [original.rows[0]] + expected,
                  try list.source.read() == source else { throw Failure.write }
            print("Approved fixture. Both appended rows verified through Accessibility.")
            guard await batch.undo(offer.id) == .removed, try list.read() == original,
                  try list.source.read() == source else { throw Failure.undo }
            print("Undo verified. Original example and source are intact.")
        } catch {
            print("TextEdit check stopped. \(error)")
            exit(1)
        }
    }
}
