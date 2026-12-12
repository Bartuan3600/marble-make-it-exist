import PipCore
import SwiftUI

/// The one small card above the pill that is not the item card. It comes only when Eti reads
/// something back: the person's words as it hears them (only words it acts on) and a spoken rule.
/// "Save as …?" and "Saved ✓" are on the pill itself.
enum RoutinePromptLook: Equatable {
    /// The words heard so far, and once they are final what Eti made of them
    /// ("Yes", "Not now", "Change", "New rule"). The pill keeps Eti's own line meanwhile.
    case heard(String, understood: String?)
    /// A rule Eti heard, and what it will hold for ("for Log invoices", "for this table").
    /// Nothing is saved before the second yes; that yes is on the pill.
    /// `heard`: words said to this card; they take the small line while they are heard.
    case rule(String, scope: String, heard: String?)

    /// Which card it is, whatever its words are: a new kind grows in, new words only change the text.
    var kind: Int {
        switch self {
        case .heard: return 0
        case .rule: return 1
        }
    }
}

extension PillLook {
    /// The person's words as heard so far, for the small card above the pill. nil: nothing heard yet.
    var heardWords: String? {
        guard let heard = voice?.heard, !heard.isEmpty, Self.isCommand(heard) else { return nil }
        return heard
    }

    /// Words Eti acts on. Speech without one of them is somebody talking nearby: it is not shown
    /// and not answered (TableRoutine.instructed asks the same question).
    static let commandWords = ["yes", "yeah", "yep", "ok", "okay", "sure", "confirm", "approve", "do it", "go ahead",
                               "no", "nope", "not now", "cancel", "stop", "undo",
                               "save", "call it", "name it",
                               "always", "never", "only", "skip", "exclude", "why"]
    static func isCommand(_ words: String) -> Bool {
        let letters = String(words.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " })
        let plain = " " + letters.split(separator: " ").joined(separator: " ") + " "
        return commandWords.contains { plain.contains(" \($0) ") } || Treat.isPraise(words)
    }

    /// The name on the save question: at most 24 characters, cut at the end.
    static func shortName(_ name: String) -> String {
        name.count > 24 ? name.prefix(24).trimmingCharacters(in: .whitespaces) + "…" : name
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
        // "Save as …?" is asked on the pill itself, one question at a time (Kai, 12 Dec): no card
        // for it. Only a name being said gets the small card, as any heard words do.
        if saveRoutineName != nil {
            return heardWords.map { .heard($0, understood: understood) }
        }
        // A plain offer: the words stand on their own small card, in place of the item card.
        if let heardWords { return .heard(heardWords, understood: understood) }
        return nil
    }

    /// What Eti says on the pill's own line while a rule or a routine is being settled: the short
    /// notes that used to stand on the card, or the question that belongs to the rule card.
    var says: String? {
        if savedLine != nil { return "Saved ✓" }       // on the pill itself, no card for it
        if let notice = routineNotice { return notice }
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
                said(words, size: 13)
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
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, prompt.kind == 0 ? 9 : 12)
        .frame(width: prompt.kind == 0 ? nil : RoutineCardView.width, alignment: .leading)
        // Heard words: the card hugs them, up to 320 wide. Longer words are cut at the front.
        .frame(maxWidth: prompt.kind == 0 ? 320 : nil, alignment: .leading)
        .fixedSize(horizontal: prompt.kind == 0, vertical: false)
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
            .frame(maxWidth: size == 13 ? nil : .infinity, alignment: .leading)
            .accessibilityLabel("Heard so far: \(words)")
    }

    private func small(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.quietInk)
            .lineLimit(1)
    }
}
