import AppKit
import SwiftUI

/// `Pip --write-voice-ui <folder>`: draws the voice and routine states of the pill side by side
/// into voice-ui.png, with made-up invoices, to check them without starting the app (no window, no
/// watcher, no microphone). The surfaces are the plain ones (no glass): an image cannot hold glass.
@MainActor
enum FrameCheck {
    static func writeVoiceUI(to folder: URL) -> Bool {
        let rows = ["INV-205 Harbor Print", "INV-206 Moss & Kettle", "INV-207 Nine Elms Studio", "INV-208 Larkspur Tea"]
        func routine(_ count: Int, checked: Bool = false) -> RoutineLook {
            RoutineLook(destination: "Numbers · Invoice Log", destinationDetail: "Invoices · A6:D8",
                        items: rows.prefix(count).enumerated().map {
                            .init(id: "\($0.offset)", label: $0.element, detail: "", state: checked ? .verified : .pending)
                        },
                        remainingCount: count, learnedFrom: ["INV-204"], verifiedRunCount: 1,
                        verifiedCount: checked ? count : 0, elapsedMS: nil)
        }
        let listening = VoiceFace(listening: true)
        var looks: [PillLook] = []
        // 1 · Offer, the mic is on.
        looks.append(PillLook(text: "Same for the other 3?", accessory: .key(yes: true), dog: .offer, demo: false,
                              routine: routine(3), voice: listening))
        // 2 · The person talks.
        var talking = looks[0]
        talking.voice?.heard = "yes, but only over 100 euros"
        looks.append(talking)
        // 2b · The words are final: what Eti understood stands under them.
        var final = talking
        final.voice?.listening = false
        final.voice?.intent = .narrow
        final.voice?.intentSummary = "Only over €100 · 2 rows"
        looks.append(final)
        // 2c · A name said to the save card: the words take its small line.
        var naming = PillLook(text: "3 rows filled · checked", accessory: .undo, dog: .done, demo: false,
                              routine: routine(3, checked: true), voice: listening)
        naming.saveRoutineName = "Log invoices"
        naming.voice?.heard = "call it invoice log"
        looks.append(naming)
        // 3 · Eti reads a rule back.
        var rule = looks[0]
        rule.pendingRule = "Round to whole euros"
        rule.fromRoutine = "Log invoices"
        rule.voice?.intent = nil
        looks.append(rule)
        // 4 · After a checked finish: save as a routine?
        var save = PillLook(text: "3 rows filled · checked", accessory: .undo, dog: .done, demo: false,
                            routine: routine(3, checked: true), voice: listening)
        save.saveRoutineName = "Log invoices"
        looks.append(save)
        // 5 · Saved. The mic is off.
        var saved = save
        saved.saveRoutineName = nil
        saved.voice = nil
        saved.routineNotice = PillLook.savedPrefix + "Invoice log”"
        looks.append(saved)
        // 6 · Next time: an offer from the saved routine.
        var again = PillLook(text: "Log the 4 new invoices?", accessory: .key(yes: true), dog: .offer, demo: false,
                             routine: routine(4), voice: listening)
        again.fromRoutine = "Log invoices"
        looks.append(again)
        // 7 · The mic is off: hold to talk. And a note on the pill's line.
        var talk = looks[0]
        talk.voice = VoiceFace(listening: false)
        talk.routineNotice = "Rule saved. Review the rows."
        looks.append(talk)
        // 8 · A result that could not be checked: nothing to undo, a quiet × to close it.
        var failedRows = routine(3)
        failedRows.items[0].state = .failed
        var failed = PillLook(text: "Stopped at row 1. Couldn’t verify.", accessory: .none, dog: .leaving, demo: false,
                              routine: failedRows)
        failed.dismissable = true
        looks.append(failed)
        // 9 · A good result once the save question is answered: Undo and the ×.
        var done = saved
        done.routineNotice = nil
        done.dismissable = true
        looks.append(done)

        let scene = PillScene()
        let strip = HStack(alignment: .bottom, spacing: 16) {
            ForEach(Array(looks.enumerated()), id: \.offset) { _, face in
                VStack(alignment: .leading, spacing: 12) {
                    if let prompt = face.prompt {
                        RoutinePrompt(prompt: prompt, scene: scene, solid: true, strong: false)
                    } else if let card = face.card {
                        RoutineCardView(routine: card, why: nil, proposes: face.proposes, runs: face.runs,
                                        solid: true, strong: false, fromRoutine: face.fromRoutine,
                                        skipped: face.skippedSummary)
                    }
                    PillLabel(face: face, scene: scene, strong: false)
                        .fixedSize()
                        .modifier(PillSurface(solid: true, strong: false, shape: Capsule()))
                }
            }
        }
        .padding(24)
        .background(Color(white: 0.86))
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: strip)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: folder.appendingPathComponent("voice-ui.png"))) != nil
    }
}
