import PipCore
import SwiftUI

/// The window's main screen, one page: on the left what Eti did today and before, each with its
/// Undo while there is one; on the right what it knows and when it may help.
/// Everything it shows comes from `AppModel`: the live run (RunStory), the saved table runs, the
/// reminder receipts, the person's rule and the brain's lessons. Offers are still answered on the pill.
struct StoryView: View {
    let model: AppModel

    static let side: CGFloat = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            head
            HStack(alignment: .top, spacing: 24) {
                HistoryList(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                KnowsPanel(model: model)
                    .frame(width: 244)
            }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 28)
        .onAppear {
            model.refreshReceipts()
            Task { await model.loadRoutines() }
        }
    }

    private var head: some View {
        HStack(spacing: 14) {
            WindowDog(state: model.story?.dog ?? (model.watching ? .hello : .asleep),
                      awake: model.story?.isLive ?? false, size: 50)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.title)
                    .tracking(-0.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                if let hint = setupHint {
                    Button(hint) { model.tab = .settings }
                        .buttonStyle(.plain)
                        .font(Theme.body(.semibold))
                } else {
                    Text(subtitle)
                        .font(Theme.body())
                        .foregroundStyle(Theme.quietInk)
                }
            }
            Spacer(minLength: 12)
            Button(model.watching ? "Pause" : "Start watching") { model.watching.toggle() }
                .buttonStyle(EtiButtonStyle(kind: model.watching ? .quiet : .honey))
            Button { model.tab = .settings } label: { Image(systemName: "gearshape") }
                .buttonStyle(EtiButtonStyle())
                .keyboardShortcut(",", modifiers: .command)
                .help("Settings")
                .accessibilityLabel("Settings")
        }
    }

    /// What Eti looks at right now, from the real state: the table routine and the mail watcher.
    private var title: String {
        guard model.watching else { return "Eti is paused" }
        var apps: [String] = []
        if !model.tableFillPaused { apps.append("Numbers") }
        if case .watching(let watched) = model.backend, !model.remindersPaused { apps.append(watched) }
        return apps.isEmpty ? "Eti is watching nothing" : "Eti is watching \(apps.formatted(.list(type: .and)))"
    }

    private var subtitle: String {
        guard model.watching else { return "It sees nothing until you start it again." }
        if model.tableFillPaused, model.remindersPaused { return "Both routines are off." }
        return model.answersByVoice ? "When Eti asks, press \(PillKey.yes.label) or say yes." : "When Eti asks, press \(PillKey.yes.label)."
    }

    /// The mail watcher needs the person. The details and the button are in Settings.
    private var setupHint: String? {
        guard model.watching, !model.remindersPaused else { return nil }
        switch model.backend {
        case .needsAccessibility: return "Mail needs Accessibility ›"
        case .noRepo, .serverStopped, .watcherStopped, .failed: return "Mail is not watched ›"
        case .off, .paused, .starting, .watching: return nil
        }
    }
}

// MARK: What Eti did

struct HistoryList: View {
    let model: AppModel

    private enum Entry: Identifiable {
        case run(id: String, at: Date?, RunStory, newest: Bool)
        case reminder(Receipt)

        var id: String {
            switch self {
            case .run(let id, _, _, _): return "run " + id
            case .reminder(let receipt): return "reminder " + receipt.id
            }
        }
        /// nil: happening now, so it stands on top.
        var at: Date? {
            switch self {
            case .run(_, let at, _, _): return at
            case .reminder(let receipt): return receipt.createdAt
            }
        }
    }

    private var entries: [Entry] {
        var list: [Entry] = []
        if let story = model.story {
            list.append(.run(id: model.storyID, at: story.phase == .asking ? nil : model.storyDate, story, newest: true))
        }
        let saved = model.tableRuns.filter { model.story == nil || $0.id != model.storyID }
        list += saved.enumerated().map { index, record in
            // The last finished run keeps its Undo while a newer offer is only asked.
            if let kept = model.keptStory, record.id == model.keptID {
                return .run(id: record.id, at: record.startedAt, kept, newest: index == 0)
            }
            return .run(id: record.id, at: record.startedAt, RunStory(record: record), newest: index == 0 && model.story == nil)
        }
        list += model.receipts.map(Entry.reminder)
        return list.sorted { ($0.at ?? .distantFuture) > ($1.at ?? .distantFuture) }
    }

    var body: some View {
        let all = entries
        let today = all.filter { $0.at.map(Calendar.current.isDateInToday) ?? true }
        let earlier = all.filter { !($0.at.map(Calendar.current.isDateInToday) ?? true) }
        let notes = [model.receiptsProblem, model.historyNote].compactMap { $0 }
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(notes, id: \.self) { note in
                    Text(note)
                        .font(Theme.small())
                        .foregroundStyle(Theme.quietInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if all.isEmpty { FirstTime() }
                section("Today", today)
                if !today.isEmpty, !earlier.isEmpty { Color.clear.frame(height: 8) }
                section("Earlier", earlier)
            }
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder private func section(_ title: String, _ entries: [Entry]) -> some View {
        if !entries.isEmpty {
            PanelTitle(title)
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    if entry.id != entries.first?.id { Rectangle().fill(Theme.line).frame(height: 1) }
                    switch entry {
                    case .run(_, let at, let story, let newest):
                        RunEntry(story: story, at: at, open: newest, undo: { model.undoRun() })
                    case .reminder(let receipt):
                        ReminderEntry(receipt: receipt, undo: { model.undo(receipt) })
                    }
                }
            }
            .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

/// The time on the left, then whatever happened.
private struct EntryFrame<Content: View>: View {
    var at: Date?
    var marked = false
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(time)
                .font(Theme.small())
                .monospacedDigit()
                .foregroundStyle(Theme.quietInk)
                .frame(width: 40, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(marked ? Theme.honey.opacity(0.22) : .clear)
    }

    private var time: String {
        guard let at else { return "Now" }
        return at.formatted(Calendar.current.isDateInToday(at) ? Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
                                                               : Date.FormatStyle().day().month(.abbreviated))
    }
}

/// One table run. The newest shows its rows; an older one opens with a click.
private struct RunEntry: View {
    let story: RunStory
    var at: Date?
    var open: Bool
    var undo: () -> Void
    @State private var toggled = false

    private var showsRows: Bool { open != toggled }

    var body: some View {
        EntryFrame(at: at, marked: story.phase == .asking || story.needsLook) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button { withAnimation(Theme.fade) { toggled.toggle() } } label: {
                    Text(story.headline)
                        .font(Theme.body(.semibold))
                        .multilineTextAlignment(.leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(showsRows ? "Hides the rows" : "Shows the rows")
                Spacer(minLength: 8)
                if story.phase == .asking {
                    ForEach(story.keys, id: \.meaning) { key in
                        KeyChip(label: key.label)
                        Text(key.meaning).font(Theme.small()).foregroundStyle(Theme.quietInk)
                    }
                } else if story.canUndo {
                    Button("Undo", action: undo)
                        .buttonStyle(EtiButtonStyle())
                        .accessibilityHint("Takes back the checked \(story.words.many)")
                }
            }
            ForEach(story.lines, id: \.self) { line in
                Text(line)
                    .font(Theme.small())
                    .foregroundStyle(Theme.quietInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showsRows {
                rows.padding(.top, 6)
            } else {
                Text(story.keysLine).font(Theme.small()).foregroundStyle(Theme.quietInk).lineLimit(1)
            }
            if let url = document {
                Button("Open in \(story.app)") { NSWorkspace.shared.open(url) }
                    .buttonStyle(EtiButtonStyle(kind: .honey))
                    .padding(.top, 6)
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(story.items) { item in
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack(spacing: 10) {
                    if story.showsMarks { MarkView(mark: item.mark) }
                    if !item.key.isEmpty {
                        Text(item.key).foregroundStyle(Theme.quietInk).frame(minWidth: 62, alignment: .leading)
                    }
                    Text(item.name).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(item.value).monospacedDigit().lineLimit(1)
                }
                .font(Theme.body())
                .frame(height: 32)
                .help(item.fields)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.key) \(item.name) \(item.value). \(item.mark.spoken)")
            }
        }
    }

    /// Only a run that still needs the person leads back to its document, when that is on disk.
    private var document: URL? {
        guard story.phase == .finished, story.needsLook || story.verifiedCount < story.items.count,
              let url = story.document, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}

private struct ReminderEntry: View {
    let receipt: Receipt
    var undo: () -> Void

    var body: some View {
        EntryFrame(at: receipt.createdAt, marked: receipt.status == .failed || receipt.status == .undoRefused) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(Theme.body(.semibold))
                Spacer(minLength: 8)
                if receipt.canUndo {
                    Button("Undo", action: undo).buttonStyle(EtiButtonStyle())
                }
            }
            Text(detail)
                .font(Theme.small())
                .foregroundStyle(Theme.quietInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        switch receipt.status {
        case .saved, .undoRefused: return "Reminder saved: \(receipt.summary)"
        case .undone: return "Reminder taken back: \(receipt.summary)"
        case .failed: return "Reminder not saved: \(receipt.summary)"
        case .pending: return "Reminder not finished: \(receipt.summary)"
        }
    }

    private var detail: String {
        let place = receipt.placeName.isEmpty ? "Reminders" : "Reminders, list \(receipt.placeName)"
        var text: String
        switch receipt.status {
        case .saved: text = "In \(place)." + (receipt.forwarded ? "" : " The brain did not hear your yes.")
        case .undone: text = receipt.note.isEmpty ? "It is gone from \(place)." : receipt.note
        case .undoRefused: text = "Undo refused. \(receipt.note)"
        case .failed: text = receipt.note
        case .pending: text = "Eti checks it at your next yes for this one."
        }
        if receipt.demo { text += " Demo." }
        return text
    }
}

/// Nothing happened yet: what to do, in one look.
private struct FirstTime: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Fill in one row.\nEti offers to do the rest.")
                    .font(Theme.title)
                    .lineSpacing(2)
                Text("Nothing changes until you say yes.")
                    .font(Theme.body())
                    .opacity(0.8)
            }
            HStack(spacing: 12) {
                WindowDog(state: .question, size: 64)
                Text("Same for the other 3?")
                    .font(Theme.body(.semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(Theme.cream, in: Capsule())
            }
        }
        .foregroundStyle(Theme.cream)
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.ink, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: What Eti knows, and when it may help

struct KnowsPanel: View {
    let model: AppModel
    @State private var draft = ""
    @State private var problem: String?
    @FocusState private var typing: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PanelTitle("What Eti knows").padding(.bottom, 8)
                example
                lessons
                rule.padding(.top, 14)
                Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 18)
                PanelTitle("When Eti may help").padding(.bottom, 4)
                ForEach(RoutineKind.allCases) { kind in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(kind.short).font(Theme.body(.medium))
                            quiet(model.isPaused(kind) ? "Off" : "Always asks first")
                        }
                        Spacer(minLength: 8)
                        HoneySwitch(label: kind.short,
                                    isOn: Binding(get: { !model.isPaused(kind) }, set: { model.setPaused(!$0, kind) }))
                    }
                    .padding(.vertical, 7)
                }
            }
            .padding(18)
        }
        .scrollIndicators(.never)
        .background(Theme.tint.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// How the newest table run was read from the person's own row.
    @ViewBuilder private var example: some View {
        if let run = model.tableRuns.first, !run.columns.isEmpty {
            let copied = run.columns.filter { $0.source != run.key }.map(\.destination)
            Text("From \(run.example), the row you typed").font(Theme.body(.medium))
                .fixedSize(horizontal: false, vertical: true)
            quiet("Looks up \(run.key) in \(run.sourceTable), then copies \(copied.formatted(.list(type: .and))) to \(run.table).")
                .padding(.top, 3)
        } else {
            quiet("Nothing yet. It learns from the first row you fill in.")
        }
    }

    /// What the brain noticed in mail. A pending lesson changes nothing until the person says yes.
    private var lessons: some View {
        ForEach(model.learned.filter { $0.status == "pending" || $0.status == "active" }) { item in
            VStack(alignment: .leading, spacing: 6) {
                Text(item.name).font(Theme.body(.medium)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if item.status == "pending" {
                        Button("Keep this") { model.answer(item, keep: true) }.buttonStyle(EtiButtonStyle(kind: .honey))
                    }
                    Button("Forget") { model.answer(item, keep: false) }.buttonStyle(EtiButtonStyle())
                }
            }
            .padding(.top, 14)
        }
    }

    private var rule: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let rule = model.rule {
                HStack(alignment: .top, spacing: 8) {
                    Text(rule.limit.sentence).font(Theme.body(.medium)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Forget") { model.forgetRule(); problem = nil }.buttonStyle(EtiButtonStyle())
                }
            }
            TextField("Tell Eti a rule", text: $draft, prompt: Text(model.rule == nil ? "Leave rows over €1,000 to me" : "Change the rule…"))
                .textFieldStyle(.plain)
                .font(Theme.body())
                .focused($typing)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(.white, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(typing ? Theme.bronze : Theme.line))
                .onSubmit(save)
                .accessibilityLabel("Tell Eti a rule")
            quiet(problem ?? "For table rows. You can also say it when Eti asks.")
        }
    }

    private func save() {
        guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        problem = model.addRule(draft)
        if problem == nil { draft = ""; typing = false }
    }

    private func quiet(_ text: String) -> some View {
        Text(text).font(Theme.small()).foregroundStyle(Theme.quietInk).fixedSize(horizontal: false, vertical: true)
    }
}

private struct PanelTitle: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(Theme.body(.semibold)).accessibilityAddTraits(.isHeader)
    }
}

/// Eti as drawn in Dog.swift, small, on the window's plain surface: no glass and no outline.
struct WindowDog: View {
    var state: DogState
    var awake = false
    var size: CGFloat

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let strong = contrast == .increased
        DogHead(state: state, awake: awake, solid: strong, contrast: strong, plain: !strong)
            .scaleEffect(size / DogPart.box)
            .frame(width: size, height: size)
    }
}

struct MarkView: View {
    var mark: RunStory.Mark

    var body: some View {
        ZStack {
            switch mark {
            case .pending, .takenBack:
                Image(systemName: "minus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.quietInk)
            case .verified:
                Circle().fill(Theme.honey)
                Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Theme.ink)
            case .unverified:
                Circle().fill(Theme.bronze)
                Image(systemName: "questionmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
            case .failed:
                Circle().fill(Theme.bronze)
                Image(systemName: "xmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

extension RunStory.Mark {
    var spoken: String {
        switch self {
        case .pending: return "Not done."
        case .verified: return "Done and checked."
        case .unverified: return "Could not be verified."
        case .failed: return "Failed."
        case .takenBack: return "Taken back."
        }
    }
}

// MARK: Small parts, shared by the window's screens

/// The window's buttons: honey for the one thing to do, a quiet tint otherwise. No outline.
struct EtiButtonStyle: ButtonStyle {
    enum Kind { case honey, quiet, paper }
    var kind = Kind.quiet
    /// The wide button at the bottom of the first-start screen.
    var wide = false

    func makeBody(configuration: Configuration) -> some View {
        Face(kind: kind, wide: wide, pressed: configuration.isPressed, label: configuration.label)
    }

    private struct Face<Label: View>: View {
        var kind: Kind
        var wide: Bool
        var pressed: Bool
        var label: Label
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: wide ? 11 : 9, style: .continuous)
            label
                .font(wide ? Theme.body(.semibold) : Theme.small(kind == .honey ? .semibold : .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .padding(.horizontal, 13)
                .frame(maxWidth: wide ? .infinity : nil)
                .frame(height: wide ? 40 : 26)
                .background {
                    switch kind {
                    case .honey: shape.fill(Theme.honey).shadow(color: Theme.ink.opacity(0.2), radius: 1, y: 1)
                    case .quiet: shape.fill(Theme.tint)
                    case .paper: shape.fill(.white).shadow(color: Theme.ink.opacity(0.14), radius: 1, y: 1)
                    }
                }
                .opacity(pressed ? 0.7 : (enabled ? 1 : 0.45))
                .contentShape(Rectangle())
        }
    }
}

/// A key as the pill names it, e.g. "⌃⏎".
struct KeyChip: View {
    var label: String

    var body: some View {
        Text(label)
            .font(Theme.small(.semibold))
            .padding(.horizontal, 7)
            .frame(minWidth: 24, minHeight: 20)
            .background(Theme.tint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
