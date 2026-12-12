import PipCore
import SwiftUI

extension PillLook {
    var answerChip: String? {
        guard let voice else { return nil }
        if let words = voice.heard, voice.listening {
            let tokens = words.lowercased().split { !$0.isLetter }
            if tokens.contains("always") || tokens.contains("never") { return "New rule" }
            switch tokens.first {
            case "save", "name", "call": return "Save"
            case "yes" where tokens.count == 1: return "Yes"
            case "no", "stop", "not": return "Not now"
            case nil: return nil
            default: return "Change"
            }
        }
        switch voice.intent {
        case .approve: return "Yes"
        case .decline: return "Not now"
        case .narrow: return pendingRule == nil ? "Change" : "New rule"
        case .addInfo: return saveRoutineName == nil ? "Change" : "Save"
        default: return nil
        }
    }
}

struct RoutinePrompt: View {
    let face: PillLook
    let scene: PillScene
    let solid: Bool
    let strong: Bool

    var body: some View {
        if face.pendingRule != nil || face.saveRoutineName != nil ||
            face.skippedSummary != nil || face.routineNotice != nil || face.fromRoutine != nil {
            VStack(alignment: .leading, spacing: 5) {
                if let summary = face.skippedSummary {
                    Text(summary).font(Theme.small(.semibold)).fixedSize(horizontal: false, vertical: true)
                }
                if let name = face.fromRoutine {
                    Text("From your routine \"\(name)\"").font(Theme.small(.semibold))
                }
                if let rule = face.pendingRule {
                    Text("New rule: \(rule)").font(Theme.body()).fixedSize(horizontal: false, vertical: true)
                    Button(face.confirmRuleAndRun ? "Yes, save and run" : "Yes, save rule", action: scene.onAccept)
                        .buttonStyle(EtiButtonStyle(kind: .honey))
                } else if let name = face.saveRoutineName {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Save as a routine?").font(Theme.body()).fontWeight(.semibold)
                            Text(name).lineLimit(2).help(name)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 6) {
                            Button("Save", action: scene.onSaveRoutine)
                                .buttonStyle(EtiButtonStyle(kind: .honey))
                            Button("Not now", action: scene.onWaveOff)
                                .buttonStyle(.plain)
                                .foregroundStyle(Theme.quietInk)
                                .accessibilityHint("Keep the completed rows without saving a routine.")
                        }.fixedSize()
                    }
                    if face.voice?.micAvailable == true { Text("Or say \"Save this as weekly invoices\"") }
                }
                if let notice = face.routineNotice { Text(notice).fontWeight(.medium) }
            }
            .font(Theme.small()).foregroundStyle(Theme.ink)
            .padding(14).frame(width: PillMetrics.cardWidth, alignment: .leading)
            .modifier(PillSurface(solid: solid, strong: strong, shape: RoundedRectangle(cornerRadius: 18)))
        }
    }
}
