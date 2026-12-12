import PipCore
import SwiftUI

/// The one small card above the pill that is not the item card. It comes only when Eti reads
/// something back: the person's words as it hears them, a spoken rule, "Save as a routine?",
/// and the name it was saved under.
enum RoutinePromptLook: Equatable {
    /// The words heard so far, and once they are final what Eti made of them
    /// ("Yes", "Not now", "Change", "New rule"). The pill keeps Eti's own line meanwhile.
    case heard(String, understood: String?)
    /// A rule Eti heard, and what it will hold for ("for Log invoices", "for this table").
    /// Nothing is saved before the second yes; that yes is on the pill.
    /// `heard`: words said to this card; they take the small line while they are heard.
    case rule(String, scope: String, heard: String?)
    /// After a checked finish. `canSay`: the microphone is on, so a spoken name works too.
    case save(name: String, canSay: Bool, heard: String?)
    /// "Saved as “Invoice log”": one line, then the card leaves.
    case saved(String)

    /// Which card it is, whatever its words are: a new kind grows in, new words only change the text.
    var kind: Int {
        switch self {
        case .heard: return 0
        case .rule: return 1
        case .save: return 2
        case .saved: return 3
        }
    }
}

extension PillLook {
    /// The person's words as heard so far, for the small card above the pill. nil: nothing heard yet.
    var heardWords: String? {
        guard let heard = voice?.heard, !heard.isEmpty else { return nil }
        return heard
    }

    /// What Eti made of the words, once they are final: Yes · Not now · Change · New rule · Save.
    /// nil while it still listens, and when it did not catch them (the pill's line says that).
    var understood: String? {
        switch voice?.intent {
        case .approve: return "Yes"
        case .decline: return "Not now"
        case .narrow:
            return pendingRule != nil || voice?.intentSummary?.hasPrefix("New rule") == true ? "New rule" : "Change"
        case .addInfo: return saveRoutineName == nil ? "Change" : "Save"
        case .unclear, nil: return nil
        }
    }

    /// The routine was just saved: the line for the card.
    var savedLine: String? {
        routineNotice.flatMap { $0.hasPrefix(Self.savedPrefix) ? $0 : nil }
    }
    static let savedPrefix = "Saved as “"

    /// The card to draw in place of the item card. nil: the item card (or none) as always.
    var prompt: RoutinePromptLook? {
        if let rule = pendingRule {
            let everywhere = " everywhere"
            if rule.hasSuffix(everywhere) {
                return .rule(String(rule.dropLast(everywhere.count)), scope: "for all Numbers routines", heard: heardWords)
            }
            return .rule(rule, scope: fromRoutine.map { "for \($0)" } ?? "for this table", heard: heardWords)
        }
        if let name = saveRoutineName {
            return .save(name: name, canSay: voice?.micAvailable == true, heard: heardWords)
        }
        if let savedLine { return .saved(savedLine) }
        // A plain offer: the words stand on their own small card, in place of the item card.
        if let heardWords { return .heard(heardWords, understood: understood) }
        return nil
    }

    /// What Eti says on the pill's own line while a rule or a routine is being settled: the short
    /// notes that used to stand on the card, or the question that belongs to the rule card.
    var says: String? {
        if let notice = routineNotice, savedLine == nil { return notice }
        guard pendingRule != nil else { return nil }
        guard confirmRuleAndRun, let rows = routine?.items.count, rows > 0 else { return "Keep this rule?" }
        return "Keep rule and fill \(rows == 1 ? "1 row" : "\(rows) rows")?"
    }
}

/// One line in 15 bold, and at most one small line under it. The same width as the item card.
struct RoutinePrompt: View {
    let prompt: RoutinePromptLook
    let scene: PillScene
    let solid: Bool
    let strong: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch prompt {
            case .heard(let words, let understood):
                said(words, size: 15)
                    .frame(minHeight: 20)
                if let understood {
                    Text(understood)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .transition(.opacity)
                        .accessibilityLabel("Understood: \(understood)")
                }
            case .rule(let rule, let scope, let heard):
                HStack(alignment: .top, spacing: 8) {
                    big(rule, lines: 2)
                    Spacer(minLength: 0)
                    // The same quiet × as on the pill, and the same wave-off: Eti leaves, the rule is not kept.
                    Button(action: scene.onWaveOff) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.ink.opacity(0.75))
                            .frame(width: 20, height: 20)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, -4)
                    .accessibilityLabel("Send Eti away")
                    .accessibilityHint("The rule is not kept.")
                }
                if let heard { said(heard, size: 12) } else { small("New rule · \(scope)") }
            case .save(let name, let canSay, let heard):
                HStack(spacing: 8) {
                    big("Save as “\(name)”?", lines: 1).help(name)
                    Spacer(minLength: 0)
                    Button("Save", action: scene.onSaveRoutine)
                        .buttonStyle(EtiButtonStyle(kind: .honey))
                        .accessibilityLabel("Save as a routine named \(name)")
                }
                .frame(minHeight: 26)
                HStack(spacing: 8) {
                    if let heard { said(heard, size: 12) } else {
                        small("Auto after 3 verified runs")
                            .help(canSay ? "Say a new name. Turn off automatic runs in Routines." : "Turn off automatic runs in Routines.")
                    }
                    Spacer(minLength: 0)
                    // A quiet no. The result and Undo stay on the pill.
                    Button("Not now", action: scene.onWaveOff)
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.quietInk)
                        .contentShape(Rectangle())
                        .accessibilityHint("Keep the completed rows without saving a routine.")
                }
            case .saved(let line):
                HStack(spacing: 8) {
                    big(line, lines: 1)
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        .frame(width: 12)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 26)
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: RoutineCardView.width, alignment: .leading)
        .modifier(PillSurface(solid: solid, strong: strong, shape: RoundedRectangle(cornerRadius: 18, style: .continuous)))
    }

    private func big(_ text: String, lines: Int) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .bold))
            .lineLimit(lines)
            .truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The person's words: quiet, in quotes, one line, cut at the front so the newest word shows.
    private func said(_ words: String, size: CGFloat) -> some View {
        Text("“\(words)”")
            .font(.system(size: size))
            .foregroundStyle(Theme.quietInk)
            .lineLimit(1)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Heard so far: \(words)")
    }

    private func small(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.quietInk)
            .lineLimit(1)
    }
}
