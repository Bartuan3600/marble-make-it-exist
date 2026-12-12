import PipCore
import SwiftUI

/// The window's pages behind the sidebar (MainWindow.swift): Home, What Eti knows, Activity, Routines.
/// Home is the summary; the other three show one part of it in full, from the same views.
/// Everything comes from `AppModel`: the live run (RunStory), the saved table runs, the reminder
/// receipts, the person's rule and the brain's lessons. Offers are still answered on the pill.
struct StoryView: View {
    let model: AppModel

    static let side: CGFloat = 30
    private static let narrow: CGFloat = 224

    var body: some View {
        Page(title: model.watchingTitle) {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 22) {
                        Banner(asks: model.story?.phase == .asking ? model.story?.line : nil, voice: model.answersByVoice)
                        TellField(model: model)
                        TeachEtiCard(teach: model.teach)
                        HistoryList(model: model, todayOnly: true)
                    }
                    .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 22) {
                        TodayCard(model: model)
                        VStack(alignment: .leading, spacing: 8) {
                            PanelTitle("What Eti can do")
                            RoutineSwitches(model: model)
                        }
                    }
                    .frame(width: Self.narrow)
                }
                AppStrip(tour: model.apps, more: { model.tab = .connectors })
                VStack(alignment: .leading, spacing: 8) {
                    PanelTitle("What Eti knows")
                    HStack(alignment: .top, spacing: 20) {
                        ExampleCard(model: model)
                        RulesCard(model: model, most: 2)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    LessonCards(model: model)
                }
            }
        } trailing: {
            PauseButton(model: model)
        }
        .onAppear {
            model.refreshReceipts()
            Task { await model.loadRoutines() }
        }
    }
}

struct ActivityView: View {
    let model: AppModel

    var body: some View {
        Page(title: "Activity") { HistoryList(model: model) }
            .onAppear { model.refreshReceipts() }
    }
}

struct KnowsView: View {
    let model: AppModel

    var body: some View {
        Page(title: "What Eti knows") {
            VStack(alignment: .leading, spacing: 22) {
                part("From your last example") { ExampleCard(model: model) }
                part("Your rules") { RulesCard(model: model) }
                if !model.lessons.isEmpty { part("Noticed in mail") { LessonCards(model: model) } }
            }
            .frame(maxWidth: 560, alignment: .leading)
        }
        .onAppear { Task { await model.loadRoutines() } }
    }

    private func part(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelTitle(title)
            content()
        }
    }
}

struct RoutinesView: View {
    let model: AppModel

    var body: some View {
        Page(title: "Routines") {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    PanelTitle("Eti can do now")
                    RoutineSwitches(model: model, detailed: true)
                    Quiet("Saved Numbers routines can run automatically after 3 verified runs. You can turn this off below.")
                    HStack {
                        PanelTitle("Learned from you")
                        Spacer(minLength: 8)
                        Menu {
                            Button("Show Eti in Numbers") { model.showInNumbers() }
                            Button("Show Eti in a file…") { model.chooseDocumentFiles() }
                            Button(model.teach.live ? "Record a routine…" : "Preview recording…") {
                                model.tab = .story
                                model.teach.startRecording()
                            }
                            .disabled(!model.teach.canStart)
                        } label: {
                            Label("Add", systemImage: "plus")
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .buttonStyle(EtiButtonStyle(kind: .honey))
                        .fixedSize()
                        .accessibilityLabel("Add a routine by showing Eti")
                    }
                    .padding(.top, 14)
                    SavedNumbersList(model: model)
                    LearnedRoutines(model: model)
                    HabitList(model: model).padding(.top, 14)
                }
                .frame(maxWidth: 560, alignment: .leading)
                VStack(alignment: .leading, spacing: 8) {
                    PanelTitle("Work Eti knows")
                    KnownProcesses()
                    PanelTitle("Eti learns next").padding(.top, 14)
                    NextSkills()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } trailing: {
            PauseButton(model: model)
        }
    }
}

// MARK: What the pages are made of

/// A title, something on its right, and the page's content, which scrolls.
struct Page<Content: View, Trailing: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(title)
                    .font(Theme.title)
                    .tracking(-0.2)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                trailing
            }
            .frame(height: 32)
            .padding(.horizontal, 28)
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 28)
            }
            .scrollIndicators(.never)
        }
        .padding(.top, 24)
    }
}

extension Page where Trailing == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, content: content, trailing: { EmptyView() })
    }
}

private struct PauseButton: View {
    let model: AppModel

    var body: some View {
        Button { model.watching.toggle() } label: {
            Label(model.watching ? "Pause" : "Start watching", systemImage: model.watching ? "pause.fill" : "play.fill")
        }
        .buttonStyle(EtiButtonStyle(kind: model.watching ? .quiet : .honey))
    }
}

private struct Card<Content: View>: View {
    var fill: Color = .white
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
    }
}

struct Quiet: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(Theme.small()).foregroundStyle(Theme.quietInk).fixedSize(horizontal: false, vertical: true)
    }
}

/// What Eti is for, in one look. While it asks, the bubble holds the real question.
private struct Banner: View {
    var asks: String?
    var voice: Bool
    static let height: CGFloat = 136

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Start.\nEti knows the rest.")
                    .font(Theme.title)
                    .lineSpacing(1)
                Text("Press \(PillKey.yes.label)\(voice ? " or say yes" : " for yes"). Until then, nothing changes.")
                    .font(Theme.body())
                    .opacity(0.82)
            }
            .fixedSize()
            Spacer(minLength: 12)
        }
        .foregroundStyle(Theme.cream)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
        .background(alignment: .trailing) {
            Circle().fill(Theme.honey).frame(width: 290, height: 290).offset(x: 92, y: 18)
        }
        .overlay(alignment: .trailing) {
            // The icon's head. Its honey tile disappears in the honey circle; its edges are cut off.
            Image(nsImage: DogImage.icon).resizable().frame(width: 216, height: 216)
                .mask(RoundedRectangle(cornerRadius: 40).padding(.horizontal, 39).padding(.vertical, 26))
                .offset(x: 26, y: 18)
        }
        .overlay(alignment: .topTrailing) {
            Text(asks ?? "I know this one.")
                .font(Theme.body(.semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .padding(.horizontal, 13)
                .frame(height: 30)
                .background(Theme.cream, in: UnevenRoundedRectangle(topLeadingRadius: 15, bottomLeadingRadius: 15,
                                                                    bottomTrailingRadius: 4, topTrailingRadius: 15))
                .offset(x: -146, y: 18)
        }
        .background(Theme.ink)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// The same as holding the talk key, for when talking does not fit: a shared office, a train.
private struct TellField: View {
    let model: AppModel
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Tell Eti", text: $text, prompt: Text("Tell Eti, for example: log these statements"))
                    .textFieldStyle(.plain)
                    .font(Theme.body())
                    .focused($typing)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(typing ? Theme.bronze : Theme.line))
                    .onSubmit(send)
                    .accessibilityLabel("Tell Eti what to do")
                Button("Go", action: send).buttonStyle(EtiButtonStyle(kind: .honey))
                    .disabled(empty || !model.watching)
            }
            if model.talkKey != .off {
                Quiet("Or hold \(model.talkKey.label) in any app and say it. Eti shows the plan first.")
            }
        }
    }

    private var empty: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }

    private func send() {
        guard !empty, model.watching else { return }
        typing = false
        model.tellEti(text)
        text = ""
    }
}

/// Counted from the same list that stands below it. Nothing is estimated.
private struct TodayCard: View {
    let model: AppModel

    var body: some View {
        let runs = model.tableRuns.filter { Calendar.current.isDateInToday($0.startedAt) }
        let reminders = model.receipts.filter { Calendar.current.isDateInToday($0.createdAt) }
        let added = runs.filter { $0.outcome != .undone }.reduce(0) { $0 + $1.verifiedCount }
        let saved = reminders.filter { $0.status == .saved || $0.status == .undoRefused }.count
        let back = runs.filter { $0.outcome == .undone }.reduce(0) { $0 + $1.verifiedCount }
            + reminders.filter { $0.status == .undone }.count
        VStack(alignment: .leading, spacing: 4) {
            line(added, added == 1 ? "step done today" : "steps done today")
            line(saved, saved == 1 ? "reminder saved" : "reminders saved")
            line(back, "taken back")
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, minHeight: Banner.height, maxHeight: Banner.height, alignment: .leading)
        .background(Theme.wash, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
    }

    private func line(_ count: Int, _ what: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text("\(count)").font(.system(size: 25, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(what).font(Theme.body())
        }
        .accessibilityElement(children: .combine)
    }
}

private struct RoutineSwitches: View {
    let model: AppModel
    var detailed = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(RoutineKind.allCases) { kind in
                if kind != RoutineKind.allCases.first { Rectangle().fill(Theme.line).frame(height: 1) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(kind.short).font(Theme.body(.semibold))
                        Spacer(minLength: 8)
                        HoneySwitch(label: kind.short,
                                    isOn: Binding(get: { !model.isPaused(kind) }, set: { model.setPaused(!$0, kind) }))
                    }
                    Quiet(detailed ? kind.example : kind.trigger)
                    if kind == .reminders, let hint = model.mailHint {
                        Button(hint) { model.tab = .settings }
                            .buttonStyle(.plain)
                            .font(Theme.small(.semibold))
                    } else {
                        Text(model.isPaused(kind) ? "Off" : (kind == .tableFill ? "See each saved routine below" : "Always asks first")).font(Theme.small(.medium))
                    }
                }
                .padding(16)
            }
        }
        .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
    }
}

/// The library that recognition compares with (ProcessLibrary.swift). Sample work, not learned from anyone.
private struct KnownProcesses: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Quiet("Eti compares what you open with these \(ProcessLibrary.all.count) samples of office work. It offers only what it can finish.")
            ForEach(ProcessLibrary.all) { process in
                HStack(spacing: 8) {
                    Text(process.name).font(Theme.body(process.canFinish ? .semibold : .regular)).lineLimit(1)
                    Spacer(minLength: 4)
                    Tag(process.canFinish ? "Takes over" : "Recognises", on: process.canFinish)
                }
                .help(process.steps.map { ($0.owner == .eti ? "Eti: " : "You: ") + $0.text }.joined(separator: "\n"))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
    }
}

/// Where this goes. Nothing here works yet, so nothing here has a switch, and each one says "Next".
private struct NextSkills: View {
    private static let skills = [
        ("text.cursor", "Write text", "Drafts a reply or a note from what you are working on."),
        ("cursorarrow.click.2", "Click and move the mouse", "For apps that have no other way in."),
        ("square.grid.2x2", "Any app", "The same idea everywhere: you do it once, Eti offers the rest."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Self.skills, id: \.1) { symbol, title, detail in
                if title != Self.skills[0].1 { Rectangle().fill(Theme.line).frame(height: 1) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 18)
                        Text(title).font(Theme.body(.semibold)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Tag("Next")
                    }
                    Quiet(detail)
                }
                .padding(16)
                .accessibilityElement(children: .combine)
            }
        }
        .background(Theme.wash, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
    }
}

struct Tag: View {
    var text: String
    var on = false
    init(_ text: String, on: Bool = false) { self.text = text; self.on = on }

    var body: some View {
        Text(text)
            .font(Theme.small(.semibold))
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(on ? Theme.honey : Theme.ink.opacity(0.08), in: Capsule())
            .fixedSize()
    }
}

/// The work apps on this Mac: where Eti works now, then where it goes next. Only their names are looked up.
private struct AppStrip: View {
    let tour: SetupTour
    var more: () -> Void

    var body: some View {
        if !tour.stops.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                PanelTitle("Your apps")
                HStack(spacing: 14) {
                    group("Works now", tour.working, on: true)
                    if !tour.working.isEmpty, !tour.later.isEmpty { Rectangle().fill(Theme.line).frame(width: 1, height: 28) }
                    group("Next", tour.later, on: false)
                    Spacer(minLength: 0)
                    Button("All ›", action: more).buttonStyle(.plain).font(Theme.small(.semibold)).fixedSize()
                        .accessibilityLabel("All connectors")
                }
                .padding(.horizontal, 16)
                .frame(height: 60)
                .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
            }
        }
    }

    @ViewBuilder private func group(_ title: String, _ stops: [SetupTour.Stop], on: Bool) -> some View {
        if !stops.isEmpty {
            HStack(spacing: 12) {
                Tag(title, on: on)
                ForEach(stops) { stop in
                    HStack(spacing: 6) {
                        AppLogo(stop: stop, size: 26)
                        Text(stop.name).font(Theme.body(.medium)).fixedSize()
                    }
                    .opacity(on ? 1 : 0.6)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The table pairs the person taught by filling in one row and saying yes. There is no form to add
/// one: the next example does it.
private struct LearnedRoutines: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ForEach(model.learnedRoutines) { routine in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(routine.title).font(Theme.body(.semibold)).lineLimit(1)
                        Spacer(minLength: 8)
                        HoneySwitch(label: routine.title,
                                    isOn: Binding(get: { routine.isOn }, set: { model.setLearned(routine, on: $0) }))
                    }
                    Quiet(detail(routine))
                    HStack {
                        Text(state(routine)).font(Theme.small(.medium))
                        Spacer(minLength: 8)
                        Button("Forget") { model.forgetLearned(routine) }
                            .buttonStyle(.plain)
                            .font(Theme.small(.semibold))
                            .accessibilityLabel("Forget \(routine.title)")
                    }
                }
                .padding(16)
                Rectangle().fill(Theme.line).frame(height: 1)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(model.learnedRoutines.isEmpty && model.savedNumbers.isEmpty ? "Teach Eti your first one" : "Teach Eti another one").font(Theme.body(.semibold))
                Quiet("Fill one row in Numbers. After Eti finishes the rest, choose Save to list the routine here.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
    }

    private func detail(_ routine: LearnedRoutine) -> String {
        let copied = routine.columns.filter { $0.source != routine.key }.map(\.destination)
        let day = routine.learnedAt.formatted(.dateTime.day().month(.abbreviated))
        return "Finds \(routine.key) and copies \(copied.formatted(.list(type: .and))), in \(routine.documentName). "
            + "Learned from your row \(routine.example), \(day)."
    }

    private func state(_ routine: LearnedRoutine) -> String {
        if !routine.isOn { return "Off" }
        return model.isPaused(.tableFill) ? "Waits: Finish the rest is off" : "Always asks first"
    }
}

/// How the newest table run was read from the person's own row.
private struct ExampleCard: View {
    let model: AppModel

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                if let run = model.tableRuns.first(where: { !$0.example.isEmpty && !$0.columns.isEmpty }) {
                    let copied = run.columns.filter { $0.source != run.key }.map(\.destination)
                    Text("From \(run.example), which you did yourself").font(Theme.body(.semibold))
                    Quiet("Looks up \(run.key) in \(run.sourceTable), then copies \(copied.formatted(.list(type: .and))) to \(run.table).")
                } else {
                    Text("Nothing learned yet").font(Theme.body(.semibold))
                    Quiet("Do something once, for example one row in Numbers. Eti sees how you did it and shows it here.")
                }
            }
        }
    }
}

/// The person's own rules, with Add. Eti follows an amount limit and names. Any other sentence is kept
/// as a note, and its tag says so, so the list never promises more than Eti does.
private struct RulesCard: View {
    let model: AppModel
    /// Home shows the newest few; the rest is one click away.
    var most = Int.max
    @State private var adding = false
    @State private var draft = ""
    @State private var problem: String?
    @FocusState private var typing: Bool

    private static let ideas = ["Leave amounts over €1,000 to me", "Leave Fern Press to me"]

    var body: some View {
        let shown = Array(model.ownRules.prefix(max(0, most - (model.rule == nil ? 0 : 1))))
        let hidden = model.ownRules.count - shown.count
        Card {
            VStack(alignment: .leading, spacing: 10) {
                if let rule = model.rule {
                    row(rule.limit.sentence, followed: true) { model.forgetRule() }
                }
                ForEach(shown) { own in
                    row(own.text, followed: own.name != nil) { model.forget(own) }
                }
                if adding {
                    field
                } else {
                    if model.rule == nil, model.ownRules.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No rules yet").font(Theme.body(.semibold))
                            Quiet("Tell Eti how you work, in your own words.")
                        }
                    }
                    HStack(spacing: 10) {
                        Button { adding = true; typing = true } label: { Label("Add", systemImage: "plus") }
                            .buttonStyle(EtiButtonStyle(kind: .honey))
                            .accessibilityLabel("Add a rule")
                        if hidden > 0 {
                            Button("\(hidden) more ›") { model.tab = .knows }.buttonStyle(.plain).font(Theme.small(.semibold))
                        }
                    }
                }
            }
        }
    }

    private func row(_ text: String, followed: Bool, forget: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text).font(Theme.body(.medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Tag(followed ? "On" : "Note", on: followed)
                .help(followed ? "Eti follows this when it fills things in." : "Eti keeps this, but can’t follow it yet.")
            Button("Forget", action: forget).buttonStyle(.plain).font(Theme.small(.semibold))
                .accessibilityLabel("Forget \(text)")
        }
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("New rule", text: $draft, prompt: Text("In your own words"))
                    .textFieldStyle(.plain)
                    .font(Theme.body())
                    .focused($typing)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Theme.cream, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(typing ? Theme.bronze : Theme.line))
                    .onSubmit(save)
                    .onExitCommand(perform: close)
                    .accessibilityLabel("New rule")
                Button("Save", action: save).buttonStyle(EtiButtonStyle(kind: .honey)).disabled(empty)
                Button("Cancel", action: close).buttonStyle(EtiButtonStyle())
            }
            HStack(spacing: 6) {
                ForEach(Self.ideas.prefix(most == Int.max ? 2 : 1), id: \.self) { idea in
                    Button(idea) { draft = idea; typing = true }
                        .buttonStyle(.plain)
                        .font(Theme.small(.medium))
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(Theme.wash, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.line))
                }
            }
            Quiet(problem ?? "Eti follows amounts and names today. Anything else is kept as a note.")
        }
        .task { typing = true }
    }

    private var empty: Bool { draft.trimmingCharacters(in: .whitespaces).isEmpty }

    private func save() {
        guard !empty else { return }
        problem = model.addRule(draft)
        if problem == nil { close() }
    }

    private func close() { draft = ""; problem = nil; typing = false; adding = false }
}

/// What the brain noticed in mail. A pending lesson changes nothing until the person says yes.
private struct LessonCards: View {
    let model: AppModel

    var body: some View {
        ForEach(model.lessons) { item in
            Card {
                HStack(spacing: 8) {
                    Text(item.name).font(Theme.body(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if item.status == "pending" {
                        Button("Keep this") { model.answer(item, keep: true) }.buttonStyle(EtiButtonStyle(kind: .honey))
                    }
                    Button("Forget") { model.answer(item, keep: false) }.buttonStyle(EtiButtonStyle())
                }
            }
        }
    }
}

// MARK: What Eti did

struct HistoryList: View {
    let model: AppModel
    /// Home shows today only; the Activity page shows everything that is kept.
    var todayOnly = false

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
        VStack(alignment: .leading, spacing: 8) {
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .font(Theme.small())
                    .foregroundStyle(Theme.quietInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            section(todayOnly ? "Activity today" : "Today", today)
            if today.isEmpty, todayOnly || earlier.isEmpty {
                if todayOnly { PanelTitle("Activity today") }
                Card {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Nothing yet\(todayOnly && !earlier.isEmpty ? " today" : "")").font(Theme.body(.semibold))
                        Quiet("What Eti does for you shows up here, with Undo.")
                    }
                }
            }
            if !todayOnly {
                if !today.isEmpty, !earlier.isEmpty { Color.clear.frame(height: 8) }
                section("Earlier", earlier)
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ entries: [Entry]) -> some View {
        if !entries.isEmpty {
            PanelTitle(title)
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    if entry.id != entries.first?.id { Rectangle().fill(Theme.line).frame(height: 1) }
                    switch entry {
                    case .run(_, let at, let story, let newest):
                        RunEntry(story: story, at: at, open: newest && (!todayOnly || story.isLive || story.needsLook), undo: { model.undoRun() })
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
            if showsRows {
                ForEach(story.lines, id: \.self) { Quiet($0) }
                rows.padding(.top, 6)
            } else {
                ForEach(story.foldedLines, id: \.self) { Quiet($0) }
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
        case .saved, .undoRefused: return "Reminder saved\(about)"
        case .undone: return "Reminder\(about) taken back"
        case .failed: return "Reminder\(about) not saved"
        case .pending: return "Reminder\(about) not finished"
        }
    }

    /// The watcher's fallback id ("desktop-<hash>") names a window, not a case. It is never shown.
    private var about: String {
        receipt.caseID.isEmpty || receipt.caseID.hasPrefix("desktop-") ? "" : " for \(receipt.caseID)"
    }

    private var detail: String {
        let place = receipt.placeName.isEmpty ? "Reminders" : "Reminders, list \(receipt.placeName)"
        var text: String
        switch receipt.status {
        case .saved: text = "\(receipt.summary), in \(place)." + (receipt.forwarded ? "" : " The brain did not hear your yes.")
        case .undone: text = receipt.note.isEmpty ? "It is gone from \(place)." : receipt.note
        case .undoRefused: text = "Undo refused. \(receipt.note)"
        case .failed: text = receipt.note
        case .pending: text = "Eti checks it at your next yes for this one."
        }
        if receipt.demo { text += " Demo." }
        return text
    }
}

struct PanelTitle: View {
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
