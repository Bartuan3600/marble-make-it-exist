import PipCore
import SwiftUI

struct SavedNumbersList: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.globalRules.isEmpty {
                Text("All Numbers routines").font(Theme.body()).fontWeight(.semibold)
                rules(model.globalRules, id: nil)
            }
            ForEach(model.savedNumbers) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(item.name).font(Theme.body()).fontWeight(.semibold)
                        Spacer()
                        Button("Remove") { model.removeSavedNumbers(item.id) }
                            .accessibilityLabel("Remove \(item.name)")
                    }
                    Quiet("\(item.sourceTable) to \(item.table), matched by \(item.key)")
                    rules(item.rules, id: item.id)
                }
                .padding(12)
                .background(Theme.tint, in: RoundedRectangle(cornerRadius: 14))
            }
            ForEach(model.localRuleSets) { item in
                Text("Rules for \(item.sourceTable) to \(item.table)").font(Theme.small(.semibold))
                rules(item.rules, id: item.id)
            }
            if let error = model.routineError { Text(error).font(Theme.small()) }
        }
    }

    private func rules(_ lines: [String], id: String?) -> some View {
        ForEach(lines, id: \.self) { line in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(line).font(Theme.small())
                    if !SavedRoutineBook.isActionable(line) { Quiet("Note only. Eti cannot apply this yet.") }
                }
                Spacer()
                Button { model.removeSavedRule(line, id: id) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove rule \(line)")
            }
        }
    }
}
