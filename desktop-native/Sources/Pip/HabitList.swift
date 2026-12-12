import PipCore
import SwiftUI

/// Kinds of documents the person entered by hand and Eti now knows. There is no form to add one:
/// two rows typed from two documents do it.
struct HabitList: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PanelTitle("Work you do often")
                Spacer(minLength: 8)
                HoneySwitch(label: "Learn from rows I type", isOn: Binding(get: { model.learnsHabits }, set: { model.learnHabits($0) }))
            }
            VStack(spacing: 0) {
                ForEach(model.habits) { habit in
                    row(habit)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Theme.body(.semibold))
                    Quiet(model.learnsHabits
                        ? "Enter two PDFs of the same kind into a table. Eti sees which label fills which column and offers the rest. For this it keeps the labels, not your values."
                        : "Eti doesn’t look at the rows you type from a PDF.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
        }
    }

    private var title: String {
        if !model.learnsHabits { return "Learning is off" }
        return model.habits.isEmpty ? "Nothing learned yet" : "Eti keeps learning"
    }

    private func row(_ habit: Habit) -> some View {
        let name = habit.process?.name ?? habit.table
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).font(Theme.body(.semibold)).lineLimit(1)
                Spacer(minLength: 8)
                HoneySwitch(label: name, isOn: Binding(get: { habit.isOn }, set: { model.setHabit(habit, on: $0) }))
            }
            Quiet("\(habit.reason). Fills \(habit.headers.formatted(.list(type: .and))) in \(habit.table).")
            HStack {
                Text(state(habit)).font(Theme.small(.medium))
                Spacer(minLength: 8)
                Button("Forget") { model.forgetHabit(habit) }
                    .buttonStyle(.plain)
                    .font(Theme.small(.semibold))
                    .accessibilityLabel("Forget \(name)")
            }
        }
        .padding(16)
    }

    private func state(_ habit: Habit) -> String {
        if !model.learnsHabits || !habit.isOn { return "Off" }
        if model.isPaused(.tableFill) { return "Waits: Finish the rest is off" }
        if let until = habit.quietUntil, until > Date() {
            return "Quiet until \(until.formatted(.dateTime.day().month(.abbreviated))), after two times no"
        }
        return habit.isUsual ? "Offers as soon as you open one" : "Offers after you type the next one"
    }
}
