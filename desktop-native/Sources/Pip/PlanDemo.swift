import AppKit
import PipCore
import SwiftUI

/// PREVIEW: the plan card in its states with made-up statements, as pictures. Nothing is read or
/// written anywhere but the PNG files.
@MainActor
enum PlanDemo {
    /// Every state by name, as the pill would get it.
    static var looks: [(name: String, look: PillLook)] {
        var offer = PillLook(text: "Looks like: Log commission statements", accessory: .key(yes: true), dog: .offer,
                             demo: true, clickAccepts: true, routine: routine(), plan: plan)
        offer.plan?.set(.readDocuments, .done, detail: "4 PDFs, already read")

        var running = offer
        running.text = "Row 4 of 4"
        running.accessory = .progress(step: 3, of: 4, stop: true)
        running.dog = .working
        running.routine = routine([.verified, .verified, .verified, .pending])
        running.plan?.set(.readDocuments, .done, detail: "4 PDFs, already read")
        running.plan?.set(.fillTable, .running, detail: "3 of 4")

        var done = running
        done.text = "4 rows filled"
        done.accessory = .undo
        done.dog = .done
        done.routine = routine(Array(repeating: .verified, count: 4))
        done.plan?.set(.fillTable, .done, detail: "4 of 4")
        done.plan?.set(.draftMail, .done)

        var failed = done
        failed.text = "3 of 4 rows filled"
        failed.routine = routine([.verified, .verified, .failed, .verified])
        failed.plan?.set(.fillTable, .failed, detail: "3 of 4")
        failed.plan?.set(.draftMail, .skipped)
        failed.plan?.steps[3].text = "Check COM-1103 in the log"

        var long = offer
        long.plan?.reasons.append("You opened both within a minute")
        long.routine?.items += (5...9).map {
            .init(id: "\($0)", label: "COM-110\($0) Nordlicht", detail: "COM-110\($0) · Nordlicht · 30 Nov 2026 · €640.00 · A\($0 + 5):D\($0 + 5)")
        }

        var wide = offer
        wide.routine?.items = offer.routine!.items.prefix(2).map {
            .init(id: $0.id, label: $0.label, detail: $0.detail.replacingOccurrences(of: " · €", with: " · Q4 2026 · Household and liability · €"))
        }
        wide.routine?.remainingCount = 2
        var conflict = offer
        conflict.plan?.leftOut = "COM-1102 differs in the log, left for you."
        conflict.plan?.set(.fillTable, .pending, detail: "3 rows")
        conflict.routine?.items.remove(at: 1)
        conflict.routine?.remainingCount = 3
        return [("conflict", conflict), ("offer", offer), ("running", running), ("done", done), ("failed", failed), ("long", long), ("wide", wide)]
    }

    /// Writes one PNG for each state into `folder`, on a plain surface: a picture has no glass.
    static func write(to folder: URL, strong: Bool = false) -> Bool {
        looks.allSatisfy { name, look in
            guard let plan = look.plan else { return false }
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            let card = PlanList(plan: plan, routine: look.routine, proposes: look.proposes, runs: look.runs, strong: strong)
                .background(Theme.cream, in: shape)
                .overlay(shape.stroke(Theme.ink, lineWidth: 2).opacity(strong ? 1 : 0))
                .compositingGroup()
                .shadow(color: Theme.paperShadow, radius: 10, y: 4)
                .padding(24)
                .background(Color(white: 0.93))
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: card)
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
            return (try? data.write(to: folder.appendingPathComponent("plan-\(name).png"))) != nil
        }
    }

    private static var plan: PlanLook {
        PlanLook(title: "Log commission statements",
                 reasons: ["Open: Nordlicht.pdf, a commission statement", "Numbers: Commission log has the same columns"],
                 steps: [.init(owner: .eti, work: .readDocuments, text: "Read the statements"),
                         .init(owner: .eti, work: .fillTable, text: "Fill the log"),
                         .init(owner: .eti, work: .draftMail, text: "Draft the mail"),
                         .init(owner: .you, work: .person, text: "Check the mail and send it")])
    }

    private static func routine(_ states: [RoutineLook.ItemState] = Array(repeating: .pending, count: 4)) -> RoutineLook {
        let rows = [("COM-1101", "Nordlicht", "€1,240.00"), ("COM-1102", "Alpenrose", "€860.50"),
                    ("COM-1103", "Hafenblick", "€2,315.00"), ("COM-1104", "Meridian", "€640.00")]
        let items = zip(rows.indices, rows).map { index, row in
            RoutineLook.Item(id: row.0, label: "\(row.0) \(row.1)",
                             detail: "\(row.0) · \(row.1) · 30 Nov 2026 · \(row.2) · A\(index + 6):D\(index + 6)", state: states[index])
        }
        return RoutineLook(destination: "Numbers · Commission log", destinationDetail: "Commission log · A6:D9",
                           items: items, remainingCount: items.count, learnedFrom: [],
                           verifiedCount: states.filter { $0 == .verified }.count)
    }
}
