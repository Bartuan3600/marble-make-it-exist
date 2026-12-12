import PipCore
import SwiftUI

/// The app window (Window.dc.html): a glass sidebar with four places and the Watching switch,
/// and a quiet content pane. Every line shows something real, or it is not there.
struct MainWindow: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationSplitView {
            // The system sidebar is Liquid Glass on macOS 26 and later.
            List(selection: Binding(get: { model.tab }, set: { model.tab = $0 ?? .today })) {
                ForEach(Tab.allCases) { tab in
                    Text(tab.rawValue)
                        .font(.system(size: 15))
                        .padding(.vertical, 6)
                        .tag(tab)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Toggle(isOn: $model.watching) {
                    Text(model.watching ? "Watching" : "Paused").font(.system(size: 15, weight: .semibold))
                }
                .toggleStyle(.switch)
                .tint(Theme.honey)
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(12)
                .accessibilityHint("Turns Eti's watching on or off")
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 240)
        } detail: {
            Group {
                switch model.tab {
                case .today: TodayView(model: model)
                case .routines: RoutinesView(model: model)
                case .history: HistoryView(model: model)
                case .settings: SettingsView(model: model)
                }
            }
            .padding(.horizontal, 56)
            .padding(.top, 28)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: 760, minHeight: 500)
    }
}

/// One row: a label left, a value or a control right, a hairline below (".line" in the design).
struct Line<Trailing: View>: View {
    var label: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 24) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).font(.system(size: 16))
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                trailing
            }
            .frame(minHeight: 62)
            Divider()
        }
    }
}

extension Line where Trailing == Text {
    init(_ label: String, value: String, detail: String? = nil) {
        self.init(label: label, detail: detail) {
            Text(value).font(.system(size: 15, weight: .semibold))
        }
    }
}

struct QuietButton: View {
    var title: String
    var action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.glass)
            .controlSize(.large)
    }
}

// MARK: Today

struct TodayView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 20) {
                Text(headline)
                    .font(.system(size: 30, weight: .bold))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let explain {
                    Text(explain)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let action {
                    Button(action.title, action: action.run)
                        .buttonStyle(.glassProminent)
                        .controlSize(.extraLarge)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            Spacer(minLength: 24)

            // What is waiting, straight from the watcher's feed.
            ForEach(waiting, id: \.id) { item in
                Line(item.text, value: item.state, detail: item.detail)
            }
            Line("Watching", value: watchingValue)
            Line(label: "Reminders", detail: remindersDetail) {
                switch model.reminders {
                case .allowed: Text("Allowed").font(.system(size: 15, weight: .semibold))
                case .notAsked: QuietButton(title: "Allow…") { model.askForReminders() }
                case .denied: QuietButton(title: "Open settings") { model.openRemindersSettings() }
                }
            }
            if model.demoMode {
                Line(label: "Demo offer", detail: "A sample, not from a mail. It saves a real reminder only if you say yes.") {
                    QuietButton(title: "Show it") { model.showDemoOffer() }
                }
            }
            if let demo = model.routineDemo {
                Line(label: "\(demo.kind.app) demo", detail: "Made-up items. Nothing is written anywhere.") {
                    QuietButton(title: "Play it") { model.playRoutineDemo() }
                }
            }
        }
        .onAppear { model.refreshAccess() }
    }

    private struct Waiting { var id: String; var text: String; var state: String; var detail: String? }

    private var waiting: [Waiting] {
        guard let feed = model.feed else { return [] }
        var rows: [Waiting] = []
        if let current = feed.current {
            let can = PillOffer(feed: current) != nil
            rows.append(Waiting(id: current.offerID, text: PillText.stripKeyHint(current.proposal.pillText),
                                state: can ? "On screen now" : "Not something Eti can do yet",
                                detail: caseLine(current.proposal.caseID, current.proposal.routineName)))
        }
        for parked in feed.parked {
            rows.append(Waiting(id: parked.offerID, text: PillText.stripKeyHint(parked.pillText),
                                state: "Waiting in its window", detail: caseLine(parked.caseID, parked.routineName)))
        }
        return rows
    }

    private func caseLine(_ caseID: String, _ routine: String) -> String {
        [caseID.hasPrefix("desktop-") ? "" : caseID, routine].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var watchingValue: String {
        switch model.backend {
        case .watching(let apps): return apps
        case .paused: return "Paused"
        case .starting: return "Starting"
        default: return "Not watching"
        }
    }

    private var headline: String {
        switch model.backend {
        case .watching(let apps):
            return waiting.isEmpty ? "Watching: \(apps). Nothing to do right now."
                                   : "Watching: \(apps). \(waiting.count == 1 ? "One offer is" : "\(waiting.count) offers are") waiting."
        case .paused: return "Eti is paused. It sees nothing."
        case .off, .starting: return "Eti is starting."
        case .needsAccessibility: return "Eti is not watching yet. It needs Accessibility."
        case .noRepo: return "Eti cannot find its local brain."
        case .serverStopped: return "The local brain stopped. Eti is not watching."
        case .watcherStopped: return "The watcher stopped. Eti is not watching."
        case .failed(let reason): return reason
        }
    }

    private var explain: String? {
        switch model.backend {
        case .watching:
            return "Eti stays off the screen. When a mail names a pay date, the dog looks up from the bottom edge with one line."
        case .needsAccessibility(let app):
            // The name macOS shows in its list is the bundle's real name, whatever the app is called here.
            let bundle = Bundle.main.bundleURL.deletingPathExtension().lastPathComponent
            let name = app.isEmpty ? bundle : (app as NSString).lastPathComponent
            return "Accessibility lets Eti read the window you have open in the apps you allow (now: \(model.watchedApps)). "
                + "macOS asks this for \(name) because the watcher runs inside it. Turn \(name) on in the list, and Eti starts watching by itself."
        case .noRepo:
            return "Etc. looks for the project folder with backend/ above the app, in PIP_REPO_ROOT, or where you point it."
        case .serverStopped(let code), .watcherStopped(let code):
            return "It ended with code \(code). The log is in the Etc. data folder under logs."
        default:
            return nil
        }
    }

    private var action: (title: String, run: () -> Void)? {
        switch model.backend {
        case .needsAccessibility: return ("Open Accessibility settings", { model.openAccessibilitySettings() })
        case .noRepo: return ("Choose folder…", { model.chooseRepo() })
        case .serverStopped, .watcherStopped, .failed: return ("Start again", { model.startBackend() })
        default: return nil
        }
    }

    private var remindersDetail: String? {
        switch model.reminders {
        case .allowed: return nil
        case .notAsked: return "macOS asks once, the first time you say yes to a follow-up."
        case .denied: return "Off. Eti cannot save or check a reminder, and says so."
        }
    }
}

// MARK: Routines (read-only)

struct RoutinesView: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !model.routinesLoaded {
                    Text("Routines come from the local brain. It is not running right now.")
                        .font(.system(size: 16)).foregroundStyle(.secondary).padding(.top, 24)
                } else if model.routines.isEmpty {
                    Text("The local brain has no routines yet.")
                        .font(.system(size: 16)).foregroundStyle(.secondary).padding(.top, 24)
                } else {
                    ForEach(model.routines) { card in
                        Line(card.title, value: card.trustLabel,
                             detail: [card.status.capitalized, "version \(card.version)"].joined(separator: " · "))
                    }
                    ForEach(model.learned) { item in
                        Line(item.name, value: item.status.capitalized,
                             detail: item.learnedFrom.isEmpty ? "Learned" : "Learned from \(item.learnedFrom)")
                    }
                    Text("Read only for now.")
                        .font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 16)
                }
            }
        }
        .task { await model.loadRoutines() }
    }
}

// MARK: History (the native receipts)

struct HistoryView: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let problem = model.receiptsProblem {
                    Text(problem).font(.system(size: 13)).foregroundStyle(.secondary).padding(.bottom, 8)
                }
                if let note = model.historyNote {
                    Text(note).font(.system(size: 14, weight: .semibold)).padding(.vertical, 10)
                }
                if model.receipts.isEmpty {
                    Text("Nothing yet. What Eti saves for you shows up here, with Undo.")
                        .font(.system(size: 16)).foregroundStyle(.secondary).padding(.top, 24)
                }
                ForEach(model.receipts) { receipt in
                    HistoryRow(receipt: receipt) { model.undo(receipt) }
                }
            }
        }
        .onAppear { model.refreshReceipts() }
    }
}

struct HistoryRow: View {
    let receipt: Receipt
    var undo: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                Text(time)
                    .font(.system(size: 13)).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 86, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(receipt.summary + (receipt.demo ? " · Demo" : "")).font(.system(size: 16))
                    Text(how).font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if receipt.canUndo {
                    QuietButton(title: "Undo", action: undo)
                        .accessibilityLabel("Undo \(receipt.summary)")
                }
            }
            .frame(minHeight: 62)
            Divider()
        }
    }

    private var time: String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(receipt.createdAt) ? "HH:mm" : "d MMM HH:mm"
        return f.string(from: receipt.createdAt)
    }

    private var how: String {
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

// MARK: Settings

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var apps = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Line(label: "Eti may look at", detail: "App names, with commas. Changing this restarts the watcher.") {
                    TextField("Mail", text: $apps)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 15))
                        .frame(width: 200)
                        .onSubmit { model.setWatchedApps(apps); apps = model.watchedApps }
                        .accessibilityLabel("Apps Eti may look at")
                }
                Line(PillKey.yes.meaning, value: "\(PillKey.yes.label) or click")
                Line(PillKey.why.meaning, value: "\(PillKey.why.label) or hover")
                Line(PillKey.waveOff.meaning, value: "\(PillKey.waveOff.label) or ×")
                Line(label: "Listen after offers", detail: listenDetail) {
                    Toggle("Listen after offers", isOn: $model.listenAfterOffers)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Theme.honey)
                }
                if model.routineDemo?.script.voice?.micAvailable == true {
                    Line(PillKey.speak.meaning, value: "\(PillKey.speak.label) or the mic chip · Demo",
                         detail: "Hold, speak, let go. \(PillKey.waveOff.label) while holding forgets the words.")
                }
                ForEach(model.keyFailures, id: \.self) { failure in
                    Line(failure, value: "Not working", detail: "Another app may hold this key. Click the pill instead.")
                }
                Line(label: "Your data", detail: model.paths.root.path) {
                    QuietButton(title: "Show in Finder") { model.showDataFolder() }
                }
                Line(label: "Local brain", detail: model.repoRoot?.path ?? "Not found") {
                    QuietButton(title: "Choose folder…") { model.chooseRepo() }
                }
                Text("The keys work only while the pill is on screen. Eti decides on this Mac only, skips password fields, and reads only the apps listed above.")
                    .font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 16)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { apps = model.watchedApps }
    }

    /// What the switch does, and that nothing listens yet (VoiceSetting.previewOnly).
    private var listenDetail: String {
        let does = "When an offer appears, Eti listens for a few seconds so you can answer by voice. "
            + "The pill shows a wave for as long as the microphone is on. Off: the microphone is never used."
        return VoiceSetting.previewOnly ? does + " Not connected yet: only the voice demo uses it." : does
    }
}
