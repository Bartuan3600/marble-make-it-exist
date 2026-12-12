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

        // While rows are written: the pill says only how far it is.
        var workingRows = routine(3)
        workingRows.items[0].state = .verified
        let working = PillLook(text: "Filling 2 of 3", accessory: .progress(step: 1, of: 3, stop: true), dog: .working,
                               demo: false, routine: workingRows)

        // Left: at rest. Right: the same look under the pointer.
        // Words Eti does not act on: no card.
        var nearby = looks[0]
        nearby.voice?.heard = "Imagine if we"
        saved.dismissable = true
        // After a run: the result alone, then the one question on the same pill, then the result again.
        var longName = save
        longName.saveRoutineName = "Invoices to Invoice Log by Invoice ID"
        save.dismissable = true
        longName.dismissable = true
        naming.dismissable = true
        let shown: [(String, PillLook, Bool)] = [
            ("Offer", looks[0], false), ("Working", working, false), ("Words heard", talking, false),
            ("Run finished · first 2.5 s", save, false), ("Then the one question", save, true),
            ("A long name", longName, true), ("A name is said", naming, true),
            ("Saved · 2 s", saved, false), ("Then the result", done, false), ("Stopped", failed, false),
            ("Someone talks nearby", nearby, false)]
        func cell(_ face: PillLook, asks: Bool, hovering: Bool) -> some View {
            let scene = PillScene()
            scene.face = face
            scene.hovering = hovering
            scene.resultRested = true
            scene.saveQuestionDue = asks
            return HStack(alignment: .bottom, spacing: PillMetrics.gap) {
                DogHead(state: face.dog, awake: false, solid: true, contrast: false, scale: PillMetrics.dogScale)
                    .offset(y: PillMetrics.dogRest)
                VStack(alignment: .leading, spacing: 12) {
                    if let prompt = scene.shownPrompt {
                        RoutinePrompt(prompt: prompt, scene: scene, solid: true, strong: false)
                    } else if scene.hidesItemCard {
                    } else if let card = face.card {
                        RoutineCardView(routine: card, why: nil, proposes: face.proposes, runs: face.runs,
                                        solid: true, strong: false, fromRoutine: face.fromRoutine,
                                        skipped: face.skippedSummary)
                    }
                    PillLabel(face: face, scene: scene, strong: false)
                        .fixedSize()
                        .modifier(PillSurface(solid: true, strong: false, shape: Capsule()))
                }
                .padding(.bottom, PillMetrics.pillLift)
            }
            .padding(.leading, PillMetrics.dogLeft)
            .frame(width: 460, height: 230, alignment: .bottomLeading)
            .clipped()                         // the screen's bottom edge cuts the chin
            .background(Color(white: 0.86))
        }
        let strip = VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("At rest").frame(width: 460, alignment: .leading)
                Text("Under the pointer").frame(width: 460, alignment: .leading)
            }
            .font(.system(size: 13, weight: .semibold))
            ForEach(Array(shown.enumerated()), id: \.offset) { _, state in
                HStack(spacing: 10) {
                    cell(state.1, asks: state.2, hovering: false)
                        .overlay(alignment: .topLeading) { Text(state.0).font(.system(size: 11)).padding(6) }
                    cell(state.1, asks: state.2, hovering: true)
                }
            }
        }
        .padding(16)
        .background(Color.white)
        .foregroundStyle(Color.black)
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: strip)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: folder.appendingPathComponent("voice-ui.png"))) != nil
    }
}
