import PipCore
import SwiftUI

/// The window's main screen: one sentence, the four steps with Eti on the current one, and plain
/// rows (a name and a mark). Three states: a finished run, a live run, no run yet.
/// Everything it shows comes from `AppModel.story` (RunStory) and the reminder receipts.
struct StoryView: View {
    let model: AppModel
    @State private var showsReceipts = false

    static let side: CGFloat = 30

    var body: some View {
        let story = model.story
        VStack(alignment: .leading, spacing: 0) {
            head(story)
            StoryStrip(stops: stops(story), current: story?.step ?? 0, told: story != nil,
                       dog: story?.dog ?? (model.watching ? .hello : .asleep), live: story?.isLive ?? false)
                .padding(.horizontal, 14)
            Group {
                if showsReceipts {
                    ReceiptList(model: model)
                } else if let story {
                    RunRows(story: story, model: model)
                } else {
                    empty
                }
            }
            .padding(.top, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            foot
        }
        .onAppear { model.refreshReceipts() }
    }

    // MARK: Head

    private func head(_ story: RunStory?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(story?.headline ?? (model.watching ? "Eti is watching." : "Eti is paused."))
                .font(Theme.title)
                .tracking(-0.2)
                .lineSpacing(2)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let line = story == nil ? idleLine : story?.subtitle {
                Text(line)
                    .font(Theme.body())
                    .foregroundStyle(Theme.quietInk)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, Self.side)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
    }

    /// What Eti looks at right now, from the real state: the table routine and the mail watcher.
    private var idleLine: String {
        guard model.watching else { return "It sees nothing." }
        var apps: [String] = []
        if !model.tableFillPaused { apps.append("Numbers") }
        if case .watching(let watched) = model.backend, !model.remindersPaused { apps.append(watched) }
        return apps.isEmpty ? "Both routines are paused." : "\(apps.joined(separator: ", ")). Work as usual."
    }

    private func stops(_ story: RunStory?) -> [StoryStrip.Stop] {
        let lines = story?.stops ?? ["You type", "Finds the table", "Asks you", "Fills the rest"]
        return zip(["Notice", "Recall", "Ask", "Finish"], lines).map { StoryStrip.Stop(name: $0, line: $1) }
    }

    // MARK: No run yet

    private var empty: some View {
        VStack(spacing: 10) {
            Text("No run yet.")
                .font(Theme.body())
                .foregroundStyle(Theme.quietInk)
            if let hint = setupHint {
                Button(hint) { model.tab = .settings }
                    .buttonStyle(EtiButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 24)
    }

    /// The mail watcher needs the person. The details and the button are in Settings.
    private var setupHint: String? {
        guard model.watching else { return nil }
        switch model.backend {
        case .needsAccessibility: return "Mail needs Accessibility ›"
        case .noRepo, .serverStopped, .watcherStopped, .failed: return "Mail is not watched ›"
        case .off, .paused, .starting, .watching: return nil
        }
    }

    // MARK: Reminders, one line

    private var savedToday: Int {
        model.receipts.filter { $0.status == .saved && Calendar.current.isDateInToday($0.createdAt) }.count
    }

    private var foot: some View {
        let known = !model.receipts.isEmpty || model.receiptsProblem != nil
        let count = savedToday
        let text = !known ? "Reminders · none yet" : "Reminders · \(count == 0 ? "none" : "\(count)") saved today"
        return Button {
            withAnimation(Theme.fade) { showsReceipts.toggle() }
        } label: {
            HStack {
                Text(text)
                Spacer()
                if known {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(showsReceipts ? 90 : 0))
                }
            }
            .font(Theme.body())
            .foregroundStyle(Theme.quietInk)
            .frame(height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!known)
        .padding(.horizontal, Self.side)
        .accessibilityLabel(text)
        .accessibilityHint(known ? (showsReceipts ? "Hides the reminders Eti saved" : "Shows the reminders Eti saved") : "")
    }
}

// MARK: The strip

/// Notice → Recall → Ask → Finish. Eti stands on the current stop; the line behind is honey as far
/// as the run got. One short line under each stop.
struct StoryStrip: View {
    struct Stop: Equatable {
        var name: String
        var line: String
    }

    var stops: [Stop]
    var current: Int
    /// There is a run: the lines are its own words. false: grey words that say what will happen.
    var told: Bool
    var dog: DogState
    var live: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let railY: CGFloat = 22

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let span = width * 0.75
                let start = width * 0.125
                let reached = span * CGFloat(current) / CGFloat(max(1, stops.count - 1))
                ZStack(alignment: .topLeading) {
                    Capsule().fill(Theme.line)
                        .frame(width: span, height: 4)
                        .offset(x: start, y: Self.railY - 2)
                    Capsule().fill(Theme.honey)
                        .frame(width: reached, height: 4)
                        .offset(x: start, y: Self.railY - 2)
                    ForEach(stops.indices, id: \.self) { index in
                        Circle().fill(index <= current ? Theme.honey : Theme.line)
                            .frame(width: 12, height: 12)
                            .offset(x: start + span * CGFloat(index) / CGFloat(max(1, stops.count - 1)) - 6, y: Self.railY - 6)
                    }
                    WindowDog(state: dog, awake: live, size: StoryStrip.dogSize)
                        .offset(x: start + reached - StoryStrip.dogSize / 2, y: Self.railY - StoryStrip.dogSize * 0.54)
                }
                .animation(reduceMotion ? Theme.fade : Theme.grow, value: current)
            }
            .frame(height: 44)
            HStack(alignment: .top, spacing: 0) {
                ForEach(stops.indices, id: \.self) { index in
                    let stop = stops[index]
                    VStack(spacing: 1) {
                        Text(stop.name)
                            .font(Theme.small(index == current ? .semibold : .regular))
                            .foregroundStyle(index == current ? Theme.ink : Theme.quietInk)
                        Text(stop.line.isEmpty ? " " : stop.line)
                            .font(Theme.body(told && index <= current ? .semibold : .regular))
                            .foregroundStyle(told && index <= current ? Theme.ink : Theme.quietInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 3)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    static let dogSize: CGFloat = 46

    private var spoken: String {
        let now = stops.indices.contains(current) ? stops[current].name : ""
        let all = stops.map { $0.line.isEmpty ? $0.name : "\($0.name): \($0.line)" }.joined(separator: ". ")
        return "Step \(current + 1) of \(stops.count), \(now). \(all)."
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

// MARK: The run's rows

struct RunRows: View {
    let story: RunStory
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if story.phase == .asking || !story.keys.isEmpty {
                    question
                    Color.clear.frame(height: 18)
                }
                let groups = story.groups
                ForEach(groups) { group in
                    HStack {
                        Text(group.title)
                            .font(Theme.small())
                            .foregroundStyle(Theme.quietInk)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if group.undo {
                            Button(group.items.count == 1 ? "Undo" : "Undo all") { model.undoRun() }
                                .buttonStyle(EtiButtonStyle())
                                .accessibilityHint("Takes back the verified \(group.items.count == 1 ? story.words.one : story.words.many)")
                        }
                    }
                    .frame(height: 28)
                    ForEach(group.items) { item in
                        StoryRow(item: item, show: canShow(item) ? { model.showRunDocument() } : nil, app: story.app)
                    }
                    if group.id != groups.last?.id { Color.clear.frame(height: 18) }
                }
            }
            .padding(.horizontal, StoryView.side)
            .padding(.bottom, 8)
            .animation(Theme.fade, value: story.groups)
        }
        .scrollIndicators(.never)
    }

    /// The pill's own line, and the keys it holds right now. The answer is still given on the pill.
    private var question: some View {
        HStack(spacing: 7) {
            Text(story.line)
                .font(Theme.body(.semibold))
                .lineLimit(1)
            Spacer(minLength: 8)
            ForEach(story.keys, id: \.meaning) { key in
                KeyChip(label: key.label)
                Text(key.meaning)
                    .font(Theme.small())
                    .foregroundStyle(Theme.quietInk)
                    .padding(.trailing, key == story.keys.last ? 0 : 6)
            }
        }
        .frame(height: 36)
        .accessibilityElement(children: .combine)
    }

    /// A row that needs a look gets a way to its document, when there is one on disk.
    private func canShow(_ item: RunStory.Item) -> Bool {
        guard item.mark == .unverified || item.mark == .failed, let url = story.document else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }
}

/// One row: its mark and its name. The pointer (or a click) opens the details.
struct StoryRow: View {
    let item: RunStory.Item
    /// Opens the document this row is in. nil: no button.
    var show: (() -> Void)?
    var app = ""
    /// This row's own Undo. nil: no button.
    var undo: (() -> Void)?

    @State private var hovering = false
    @State private var pinned = false

    private var open: Bool { (hovering || pinned) && (!item.detail.isEmpty || undo != nil) }

    var body: some View {
        HStack(spacing: 12) {
            MarkView(mark: item.mark)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(Text(item.key).fontWeight(.bold))\(item.key.isEmpty ? "" : " ")\(item.name)")
                    .font(Theme.body())
                    .lineLimit(1)
                if open, !item.detail.isEmpty {
                    Text(item.detail)
                        .font(Theme.small())
                        .monospacedDigit()
                        .foregroundStyle(Theme.quietInk)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let show {
                Button("Show in \(app)", action: show)
                    .buttonStyle(EtiButtonStyle(kind: .honey))
                    .accessibilityHint("Opens the document")
            }
            if open, let undo {
                Button("Undo", action: undo)
                    .buttonStyle(EtiButtonStyle(kind: .paper))
            }
        }
        .frame(height: open ? 46 : 36)
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .background(open ? Theme.tint : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.leading, -9)
        .padding(.trailing, -6)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { pinned.toggle() }
        .animation(Theme.fade, value: open)
        .help(item.fields)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.key) \(item.name). \(item.mark.spoken)")
        .accessibilityValue(item.fields)
    }
}

struct MarkView: View {
    var mark: RunStory.Mark

    var body: some View {
        ZStack {
            switch mark {
            case .pending, .takenBack:
                Circle().fill(Theme.line)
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

// MARK: The reminder receipts

/// What Eti saved in Reminders, newest first, with Undo on the row under the pointer.
struct ReceiptList: View {
    let model: AppModel

    var body: some View {
        let today = model.receipts.filter { Calendar.current.isDateInToday($0.createdAt) }
        let earlier = model.receipts.filter { !Calendar.current.isDateInToday($0.createdAt) }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach([model.receiptsProblem, model.historyNote].compactMap { $0 }, id: \.self) { note in
                    Text(note)
                        .font(Theme.small())
                        .foregroundStyle(Theme.quietInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 8)
                }
                section("Today", today)
                if !today.isEmpty, !earlier.isEmpty { Color.clear.frame(height: 18) }
                section("Earlier", earlier)
            }
            .padding(.horizontal, StoryView.side)
            .padding(.bottom, 8)
        }
        .scrollIndicators(.never)
        .onAppear { model.refreshReceipts() }
    }

    @ViewBuilder private func section(_ title: String, _ receipts: [Receipt]) -> some View {
        if !receipts.isEmpty {
            Text(title)
                .font(Theme.small())
                .foregroundStyle(Theme.quietInk)
                .frame(height: 28)
                .accessibilityAddTraits(.isHeader)
            ForEach(receipts) { receipt in
                StoryRow(item: item(receipt), undo: receipt.canUndo ? { model.undo(receipt) } : nil)
            }
        }
    }

    private func item(_ receipt: Receipt) -> RunStory.Item {
        let mark: RunStory.Mark
        switch receipt.status {
        case .saved: mark = .verified
        case .undone: mark = .takenBack
        case .undoRefused: mark = .unverified
        case .failed: mark = .failed
        case .pending: mark = .pending
        }
        let detail = "\(time(receipt)) · \(how(receipt))"
        return RunStory.Item(id: receipt.id, key: "", name: receipt.summary + (receipt.demo ? " · Demo" : ""),
                             detail: detail, fields: detail, mark: mark)
    }

    private func time(_ receipt: Receipt) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDateInToday(receipt.createdAt) ? "HH:mm" : "d MMM HH:mm"
        return formatter.string(from: receipt.createdAt)
    }

    private func how(_ receipt: Receipt) -> String {
        let place = receipt.placeName.isEmpty ? "Reminders" : "Reminders, list \(receipt.placeName)"
        switch receipt.status {
        case .saved: return "Saved in \(place)" + (receipt.forwarded ? "" : " · the brain did not hear your yes")
        case .undone: return receipt.note.isEmpty ? "Undone" : "Undone · \(receipt.note)"
        case .undoRefused: return "Undo refused · \(receipt.note)"
        case .failed: return "Not saved · \(receipt.note)"
        case .pending: return "Not finished. Eti checks it at your next yes for this one."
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
