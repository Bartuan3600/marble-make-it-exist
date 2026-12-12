import PipCore
import SwiftUI

/// Saved Numbers routines and their rules, drawn like "Learned from you" below them: a white
/// card with a hairline edge, one block per routine, quiet words for what can be taken away.
struct SavedNumbersList: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.globalRules.isEmpty {
                card {
                    Text("All Numbers routines").font(Theme.body(.semibold))
                    rules(model.globalRules, id: nil)
                }
            }
            ForEach(model.savedNumbers) { item in
                card {
                    HStack {
                        Text(item.name).font(Theme.body(.semibold)).lineLimit(1)
                        Spacer(minLength: 8)
                        Button("Forget") { model.removeSavedNumbers(item.id) }
                            .buttonStyle(.plain)
                            .font(Theme.small(.semibold))
                            .accessibilityLabel("Forget \(item.name)")
                    }
                    Quiet("\(item.sourceTable) to \(item.table), matched by \(item.key)")
                    rules(item.rules, id: item.id)
                }
            }
            ForEach(model.localRuleSets) { item in
                card {
                    Text("\(item.sourceTable) to \(item.table)").font(Theme.body(.semibold)).lineLimit(1)
                    rules(item.rules, id: item.id)
                }
            }
            if let error = model.routineError { Quiet(error) }
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
    }

    /// A small "Rules" label, then one row per rule under a hairline, each with its own "Remove".
    @ViewBuilder
    private func rules(_ lines: [String], id: String?) -> some View {
        if !lines.isEmpty {
            Text("Rules")
                .font(Theme.small(.semibold))
                .foregroundStyle(Theme.quietInk)
                .padding(.top, 8)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            ForEach(lines, id: \.self) { line in
                VStack(spacing: 0) {
                    Rectangle().fill(Theme.line).frame(height: 1)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(line).font(Theme.small()).lineLimit(1)
                            if !SavedRoutineBook.isActionable(line) { Quiet("Note only. Eti cannot apply this yet.") }
                        }
                        Spacer(minLength: 8)
                        Button("Remove") { model.removeSavedRule(line, id: id) }
                            .buttonStyle(.plain)
                            .font(Theme.small(.semibold))
                            .accessibilityLabel("Remove rule \(line)")
                    }
                    .frame(minHeight: 30)
                }
            }
        }
    }
}
